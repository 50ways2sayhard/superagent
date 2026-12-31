import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/config/model_presets.dart';
import '../../../../core/models/hub_models.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/error_callout.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/live_status_region.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../roles/role_card.dart';
import '../shared/main_session_activation_form.dart';
import '../shared/thinking_level_options.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// 主会话模型配置管理面板（`hub.yaml` `main_session.model`）
class MainSessionStage extends StatelessWidget {
  const MainSessionStage({
    super.key,
    required this.conn,
    required this.gov,
    required this.scrollController,
  });

  final HubConnectionState conn;
  final GovernanceState gov;
  final ScrollController scrollController;

  @override
  Widget build(BuildContext context) {
    return StageScrollBody(
      scrollKey: const Key('shell.mainSessionStage'),
      controller: scrollController,
      children: [MainSessionSection(conn: conn, gov: gov)],
    );
  }
}

/// Displays and updates the active Main Session model (`main_session.model`).
class MainSessionSection extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;

  const MainSessionSection({super.key, required this.conn, required this.gov});

  @override
  State<MainSessionSection> createState() => _MainSessionSectionState();
}

class _MainSessionSectionState extends State<MainSessionSection> {
  static const _customModelSentinel = '__custom_model__';

  static const _fallbackModelsByProvider =
      ModelPresets.defaultMainSessionModelsByProvider;

  final _customModelController = TextEditingController();

  String _provider = ModelPresets.defaultMainSessionProvider;
  String _modelId = ModelPresets.defaultMainSessionModelId;
  String _thinkingLevel = kDefaultThinkingSentinel;
  bool _customModelMode = false;
  bool _dirty = false;
  bool _awaitingSave = false;
  int? _saveStartNonce;
  int? _saveErrorStartNonce;
  String? _formError;

  @override
  void initState() {
    super.initState();
    _syncFromGov();
  }

  @override
  void didUpdateWidget(covariant MainSessionSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dirty &&
        widget.gov.mainSessionModel != oldWidget.gov.mainSessionModel) {
      _syncFromGov();
    }
  }

  void _onGovernanceState(BuildContext context, GovernanceState gov) {
    if (!_awaitingSave) return;
    final successAdvanced =
        _saveStartNonce != null && gov.saveSuccessNonce != _saveStartNonce;
    if (successAdvanced) {
      if (gov.lastSaveAction == 'main_session.save') {
        setState(() {
          _awaitingSave = false;
          _saveStartNonce = null;
          _saveErrorStartNonce = null;
          _dirty = false;
          _syncFromGov(gov);
        });
        ActionToastScope.maybeOf(context)?.showInfo('主会话模型已更新并生效');
        return;
      }
      _saveStartNonce = gov.saveSuccessNonce;
    }
    final errorAdvanced =
        _saveErrorStartNonce != null &&
        gov.saveErrorNonce != _saveErrorStartNonce;
    if (errorAdvanced) {
      if (gov.lastSaveAction == 'main_session.save') {
        setState(() {
          _awaitingSave = false;
          _saveStartNonce = null;
          _saveErrorStartNonce = null;
        });
      } else {
        _saveErrorStartNonce = gov.saveErrorNonce;
      }
    }
  }

  void _syncFromGov([GovernanceState? source]) {
    final gov = source ?? widget.gov;
    final current = gov.mainSessionModel;
    final catalog = gov.modelCatalog;
    if (current != null) {
      _provider = current.provider;
      _modelId = current.modelId;
      _thinkingLevel = current.thinkingLevel ?? kDefaultThinkingSentinel;
      _customModelController.text = current.modelId;
      _customModelMode = false;
      return;
    }
    if (catalog != null && catalog.providers.isNotEmpty) {
      _provider = catalog.defaultProvider?.isNotEmpty == true
          ? catalog.defaultProvider!
          : catalog.providers.first.id;
      _modelId = catalog.defaultModelId?.isNotEmpty == true
          ? catalog.defaultModelId!
          : (catalog.modelIdsForProvider(_provider).firstOrNull ?? '');
      _thinkingLevel = kDefaultThinkingSentinel;
      _customModelController.text = _modelId;
      _customModelMode = false;
    }
  }

  @override
  void dispose() {
    _customModelController.dispose();
    super.dispose();
  }

  Map<String, String> _providerItems() {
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
    final current = widget.gov.mainSessionModel;
    if (current != null) {
      addProvider(current.provider);
    }
    if (catalog == null || catalog.providers.isEmpty) {
      for (final key in kRoleProviderLabels.keys) {
        addProvider(key);
      }
    }
    addProvider(_provider);
    return map;
  }

  Map<String, String> _modelItems() {
    final models = <String>{};
    final catalog = widget.gov.modelCatalog;
    if (catalog != null) {
      models.addAll(catalog.modelIdsForProvider(_provider));
    }
    final current = widget.gov.mainSessionModel;
    if (current != null &&
        current.provider == _provider &&
        current.modelId.trim().isNotEmpty) {
      models.add(current.modelId.trim());
    }
    if (catalog == null || catalog.modelIdsForProvider(_provider).isEmpty) {
      for (final m in _fallbackModelsByProvider[_provider] ?? const []) {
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

  void _onProviderChanged(String? next) {
    if (next == null || next.isEmpty) return;
    final catalogModels =
        widget.gov.modelCatalog?.modelIdsForProvider(next) ?? const [];
    final current = widget.gov.mainSessionModel;
    final suggestedModel =
        (current != null && current.provider == next
            ? current.modelId
            : null) ??
        catalogModels.firstOrNull ??
        _fallbackModelsByProvider[next]?.firstOrNull ??
        '';
    setState(() {
      _dirty = true;
      _formError = null;
      _provider = next;
      if (!_customModelMode) {
        _modelId = suggestedModel;
        _customModelController.text = suggestedModel;
      }
    });
  }

  bool get _hasChanges {
    final current = widget.gov.mainSessionModel;
    final effectiveModel = _customModelMode
        ? _customModelController.text.trim()
        : _modelId.trim();
    final effectiveThinking = _thinkingLevel == kDefaultThinkingSentinel
        ? null
        : _thinkingLevel;
    if (current == null) {
      return _provider.trim().isNotEmpty && effectiveModel.isNotEmpty;
    }
    return _provider.trim() != current.provider ||
        effectiveModel != current.modelId ||
        effectiveThinking != current.thinkingLevel;
  }

  void _save() {
    if (_awaitingSave) return;
    final provider = _provider.trim();
    final modelId = (_customModelMode ? _customModelController.text : _modelId)
        .trim();
    if (provider.isEmpty || modelId.isEmpty) {
      setState(() => _formError = '请选择或填写服务商与模型标识');
      return;
    }
    final govState = context.read<GovernanceBloc>().state;
    setState(() {
      _formError = null;
      _awaitingSave = true;
      _saveStartNonce = govState.saveSuccessNonce;
      _saveErrorStartNonce = govState.saveErrorNonce;
    });
    context.read<GovernanceBloc>().add(
      GovernanceMainSessionModelSaved(
        MainSessionModelView(
          provider: provider,
          modelId: modelId,
          thinkingLevel: _thinkingLevel == kDefaultThinkingSentinel
              ? null
              : _thinkingLevel,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final gov = widget.gov;
    final isAdmin = widget.conn.user?.admin == true;
    final current = gov.mainSessionModel;
    final isUnconfigured = !gov.mainSessionConfigurable && current == null;
    final showDegradedWarning =
        widget.conn.isMainSessionDegraded || (!gov.isLoading && isUnconfigured);
    final reasonText = formatDegradedReasons(widget.conn.degradedReasons);
    final reasonSuffix = reasonText.isNotEmpty ? '（原因：$reasonText）' : '';

    return BlocListener<GovernanceBloc, GovernanceState>(
      listener: _onGovernanceState,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SemanticHeading(
            level: 2,
            child: Text(
              '主会话模型',
              key: const Key('shell.mainSession.section'),
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '主会话负责评估请求、路由分单并汇总角色回复；修改后立即热切换生效，并同步保存至 hub.yaml。',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          ),
          if (!isAdmin) ...[
            const SizedBox(height: 8),
            const StageReadOnlyBanner(message: '当前为只读视图（仅管理员可修改主会话模型）'),
          ],
          const SizedBox(height: 10),
          if (showDegradedWarning) ...[
            Builder(
              builder: (_) {
                const degradedTitle = '主会话未启用：对话路由、角色协作与 /plan 规划已停用';
                final degradedBody = isUnconfigured
                    ? '当前 Hub 运行在显式接纳模式（尚未配置主会话）。$reasonSuffix\n'
                          '${isAdmin ? '你可以在下方直接输入模型提供商 API Key 并选择默认模型，无需切换到终端即可立即热启用主会话。' : '请联系 Hub 管理员在应用内完成主会话模型与凭据配置。'}'
                    : '当前主会话处于降级状态。$reasonSuffix\n'
                          '${isAdmin ? '请检查下方主会话模型配置与凭据，或在修复后重启本机服务以恢复主会话。' : '请联系 Hub 管理员检查主会话模型与凭据配置。'}';
                return ErrorCallout.custom(
                  key: const Key('shell.mainSession.degradedWarning'),
                  padding: const EdgeInsets.all(14),
                  borderRadius: AppVisualTokens.radiusMd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LiveStatusRegion(
                        label: '$degradedTitle $degradedBody',
                        kind: LiveStatusKind.alert,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  LucideIcons.triangleAlert,
                                  size: 16,
                                  color: tokens.dangerText,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    degradedTitle,
                                    style: theme.typography.body.sm.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: tokens.dangerText,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              degradedBody,
                              style: theme.typography.body.xs.copyWith(
                                color: theme.colors.foreground,
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (widget.conn.localHubSupported &&
                          widget.conn.isLocalMode) ...[
                        const SizedBox(height: 10),
                        SaButton.custom(
                          key: const Key(
                            'shell.mainSession.restartLocalButton',
                          ),
                          variant: SaButtonVariant.outline,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: () async {
                            final bloc = context.read<ConnectionBloc>();
                            if (widget.conn.localInspection?.running == false) {
                              bloc.add(const LocalHubRestartRequested());
                              return;
                            }
                            final confirmed = await showConfirmActionDialog(
                              context,
                              title: '重启本机 SuperAgent 服务？',
                              description: '重启后，本机正在执行的工单与 Agent 进程将被中断，且与本机 Hub 的连接会短暂断开。',
                              confirmLabel: '确认重启',
                              destructive: true,
                            );
                            if (!confirmed || !context.mounted) return;
                            bloc.add(const LocalHubRestartRequested());
                          },
                          child: const Text('重启本机服务'),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 12),
          ],
          if (gov.isLoading && isUnconfigured)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: AsyncLoadingIndicator(label: '正在加载主会话配置…')),
            )
          else if (isUnconfigured) ...[
            if (isAdmin)
              Container(
                key: const Key('shell.mainSession.activationCard'),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: tokens.elevated,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: MainSessionActivationForm(gov: gov),
              )
            else
              const StageEmptyCard(
                cardKey: Key('shell.mainSession.unconfigured'),
                icon: LucideIcons.sparkles,
                title: '等待管理员启用主会话模型',
                description: '当前账号为只读成员，需由 Hub 管理员完成主会话凭据与模型配置。',
              ),
          ] else
            SaCard(
              padding: EdgeInsets.zero,
              key: const Key('shell.mainSession.card'),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            current != null
                                ? '当前生效模型：${roleProviderLabel(current.provider)} / ${current.modelId}${current.thinkingLevel != null && current.thinkingLevel!.isNotEmpty ? '（思考强度：${thinkingLevelLabel(current.thinkingLevel!)}）' : ''}'
                                : '尚未获取当前模型',
                            key: const Key('shell.mainSession.currentModel'),
                            style: theme.typography.body.sm.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        SaBadge.custom(
                          variant: gov.mainSessionConfigurable
                              ? SaBadgeVariant.neutral
                              : SaBadgeVariant.outline,
                          child: Text(
                            gov.mainSessionConfigurable ? '支持热切换' : '只读',
                          ),
                        ),
                      ],
                    ),
                    if (isAdmin && gov.mainSessionConfigurable) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: SaSelect<String>(
                              key: const Key(
                                'shell.mainSession.providerSelect',
                              ),
                              labelWidget: const Text('模型服务商'),
                              placeholder: '选择服务商',
                              options: [
                                for (final entry in (_providerItems()).entries)
                                  SaSelectOption<String>(
                                    value: entry.value,
                                    label: entry.key,
                                  ),
                              ],
                              value: _provider,
                              onChangedNullable: _onProviderChanged,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SaSelect<String>(
                              key: const Key('shell.mainSession.modelSelect'),
                              labelWidget: const Text('使用模型'),
                              placeholder: '选择模型',
                              options: [
                                for (final entry in (_modelItems()).entries)
                                  SaSelectOption<String>(
                                    value: entry.value,
                                    label: entry.key,
                                  ),
                              ],
                              value: _customModelMode
                                  ? _customModelSentinel
                                  : _modelId,
                              onChangedNullable: (v) {
                                if (v == null) return;
                                setState(() {
                                  _dirty = true;
                                  _formError = null;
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
                        const SizedBox(height: 10),
                        SaTextField(
                          key: const Key('shell.mainSession.customModelField'),
                          controller: _customModelController,
                          onChanged: (_) => setState(() {
                            _dirty = true;
                            _formError = null;
                          }),
                          labelWidget: const Text('自定义模型标识'),
                          hint: '输入完整模型名称',
                        ),
                      ],
                      const SizedBox(height: 10),
                      SaSelect<String>(
                        key: const Key('shell.mainSession.thinkingSelect'),
                        labelWidget: const Text('思考强度'),
                        placeholder: '选择思考强度',
                        options: [
                          for (final entry in (thinkingLevelSelectItems(
                            allowedLevels: kAllThinkingLevels,
                            currentValue:
                                _thinkingLevel == kDefaultThinkingSentinel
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
                          if (v == null) return;
                          setState(() {
                            _dirty = true;
                            _formError = null;
                            _thinkingLevel = v;
                          });
                        },
                      ),
                      if (_formError != null ||
                          (!_awaitingSave &&
                              gov.lastSaveAction == 'main_session.save' &&
                              gov.saveError != null)) ...[
                        const SizedBox(height: 10),
                        FormErrorBanner(
                          message: _formError ?? gov.saveError!,
                          messageKey: const Key('shell.mainSession.formError'),
                        ),
                      ],
                      const SizedBox(height: 12),
                      SaButton.custom(
                        key: const Key('shell.mainSession.saveButton'),
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        leading: gov.isSaving
                            ? const SizedBox(
                                width: 12,
                                height: 12,
                                child: SaSpinner(size: SaSpinnerSize.sm),
                              )
                            : null,
                        onPressed: (gov.isSaving || !_hasChanges)
                            ? null
                            : _save,
                        child: Text(gov.isSaving ? '保存中…' : '保存并应用'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
