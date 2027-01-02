import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:url_launcher/url_launcher.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/utils/external_url.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../state/governance_bloc.dart';
import '../../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/widgets/app_dialog.dart';

Future<bool?> showPluginAuthDialog(
  BuildContext context, {
  required IntegrationView integration,
  InstalledPluginView? plugin,
}) {
  final govBloc = context.read<GovernanceBloc>();
  return showAppDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (dialogCtx) => BlocProvider.value(
      value: govBloc,
      child: Semantics(
        role: SemanticsRole.dialog,
        container: true,
        explicitChildNodes: true,
        scopesRoute: true,
        namesRoute: true,
        label:
            '登录授权 · ${integration.name.isEmpty ? integration.id : integration.name}',
        child: SaDialog.custom(
          constraints: responsiveDialogConstraints(
            dialogCtx,
            minWidth: 440,
            maxWidth: 600,
          ),
          child: _PluginAuthDialogBody(
            integration: integration,
            plugin: plugin,
          ),
        ),
      ),
    ),
  );
}

class _PluginAuthDialogBody extends StatefulWidget {
  final IntegrationView integration;
  final InstalledPluginView? plugin;

  const _PluginAuthDialogBody({required this.integration, this.plugin});

  @override
  State<_PluginAuthDialogBody> createState() => _PluginAuthDialogBodyState();
}

class _PluginAuthDialogBodyState extends State<_PluginAuthDialogBody> {
  final _manualCodeCtrl = TextEditingController();
  late List<String> _availableModes;
  String? _selectedMode;
  IntegrationAuthBeginView? _begin;
  VaultCredentialSummaryView? _vault;
  String? _statusMessage;
  String? _error;
  bool _loading = false;
  bool _completed = false;
  bool _manualOpen = false;

  @override
  void initState() {
    super.initState();
    final metaModes =
        widget.integration.status.pluginMeta?.authModes ?? const [];
    if (metaModes.isNotEmpty) {
      _availableModes = metaModes;
    } else if (widget.plugin?.authMode != null &&
        widget.plugin!.authMode != 'none') {
      _availableModes = [widget.plugin!.authMode!];
    } else {
      _availableModes = const [];
    }
    _selectedMode = _availableModes.isNotEmpty ? _availableModes.first : null;
    _vault = widget.integration.status.vault;
    _startBegin();
  }

  @override
  void dispose() {
    _manualCodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _startBegin({String? mode}) async {
    final targetMode = mode ?? _selectedMode;
    setState(() {
      _selectedMode = targetMode;
      _loading = true;
      _error = null;
      _statusMessage = null;
      _completed = false;
    });
    try {
      final res = await context.read<GovernanceBloc>().beginIntegrationAuth(
        id: widget.integration.id,
        mode: targetMode,
      );
      if (!mounted) return;
      setState(() {
        _begin = res;
        _selectedMode = res.mode;
        _statusMessage = res.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = formatHubError(e, fallbackPrefix: '发起授权失败');
        _loading = false;
      });
    }
  }

  Future<void> _pollStatus() async {
    final sessionId = _begin?.sessionId;
    if (sessionId == null || sessionId.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await context.read<GovernanceBloc>().pollIntegrationAuth(
        id: widget.integration.id,
        sessionId: sessionId,
      );
      if (!mounted) return;
      if (res.status == 'completed') {
        setState(() {
          _completed = true;
          _vault = res.vault ?? _vault;
          _statusMessage = res.message ?? '授权已完成';
          _loading = false;
        });
      } else if (res.status == 'pending') {
        setState(() {
          _statusMessage = res.message ?? '仍在等待浏览器确认授权，请完成后再次检查。';
          _loading = false;
        });
      } else {
        setState(() {
          _error = res.message ?? '授权未完成（${res.status}）';
          _loading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = formatHubError(e, fallbackPrefix: '检查授权状态失败');
        _loading = false;
      });
    }
  }

  Future<void> _submitManualCode() async {
    final sessionId = _begin?.sessionId;
    final code = _manualCodeCtrl.text.trim();
    if (sessionId == null || sessionId.isEmpty) return;
    if (code.isEmpty) {
      setState(() => _error = '请输入授权码');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await context.read<GovernanceBloc>().completeIntegrationAuth(
        id: widget.integration.id,
        sessionId: sessionId,
        code: code,
      );
      if (!mounted) return;
      if (res.ok) {
        setState(() {
          _completed = true;
          _vault = res.vault ?? _vault;
          _statusMessage = res.message ?? '授权已完成';
          _loading = false;
        });
      } else {
        setState(() {
          _error = res.message ?? '授权码校验失败';
          _loading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = formatHubError(e, fallbackPrefix: '提交授权码失败');
        _loading = false;
      });
    }
  }

  Future<void> _logout() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await context.read<GovernanceBloc>().logoutIntegrationAuth(
        id: widget.integration.id,
      );
      if (!mounted) return;
      setState(() {
        _completed = false;
        _vault = null;
        _statusMessage = res.message ?? '已清除登录态';
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = formatHubError(e, fallbackPrefix: '退出登录失败');
        _loading = false;
      });
    }
  }

  Future<void> _openUrl(String rawUrl) async {
    final uri = parseAllowedExternalUri(rawUrl);
    if (uri == null) return;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      ActionToastScope.maybeOf(context)?.showInfo('无法自动打开浏览器，请手动复制链接');
    }
  }

  String _modeLabel(String mode) => switch (mode) {
    'device_code' => '设备码登录',
    'browser_redirect' => '浏览器 OAuth',
    'external_cli' => '终端 CLI 登录',
    _ => mode,
  };

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final maxHeight = responsiveDialogMaxHeight(
      context,
      maxHeight: 680,
      viewportFraction: 0.85,
    );
    final begin = _begin;
    final activeVault = _vault;

    return BlocListener<GovernanceBloc, GovernanceState>(
      listener: (ctx, gov) {
        if (_completed) return;
        for (final item in gov.integrations) {
          if (item.id == widget.integration.id) {
            final vault = item.status.vault;
            if (vault != null &&
                vault.configured &&
                !vault.expired &&
                item.status.state == 'connected') {
              setState(() {
                _completed = true;
                _vault = vault;
                _statusMessage = '授权成功';
                _error = null;
              });
            }
            break;
          }
        }
      },
      child: ConstrainedBox(
        key: const Key('shell.plugins.authDialog'),
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    LucideIcons.shieldCheck,
                    size: 17,
                    color: tokens.textPrimary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SemanticHeading(
                      level: 2,
                      child: Text(
                        '登录授权 · ${widget.integration.name.isEmpty ? widget.integration.id : widget.integration.name}',
                        style: theme.typography.body.md.copyWith(
                          fontWeight: FontWeight.w600,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_availableModes.length > 1) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final m in _availableModes)
                      SaButton.custom(
                        key: Key('shell.plugins.auth.mode.$m'),
                        variant: _selectedMode == m
                            ? SaButtonVariant.primary
                            : SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: _loading ? null : () => _startBegin(mode: m),
                        child: Text(_modeLabel(m)),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              if (_error != null) ...[
                FormErrorBanner(
                  message: _error!,
                  padding: const EdgeInsets.all(10),
                  margin: const EdgeInsets.only(bottom: 10),
                  borderRadius: AppVisualTokens.radiusMd,
                ),
              ],
              if (_completed) ...[
                Container(
                  key: const Key('shell.plugins.auth.successBanner'),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: tokens.statusSuccessSurface,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusMd,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '授权成功',
                        style: theme.typography.body.sm.copyWith(
                          fontWeight: FontWeight.w600,
                          color: tokens.statusSuccess,
                        ),
                      ),
                      if (_statusMessage != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          _statusMessage!,
                          style: theme.typography.body.xs.copyWith(
                            color: tokens.textSecondary,
                          ),
                        ),
                      ],
                      if (activeVault != null && activeVault.configured) ...[
                        const SizedBox(height: 6),
                        Text(
                          '登录凭据已安全保存${activeVault.accountLabel != null ? ' · ${activeVault.accountLabel}' : ''}',
                          style: theme.typography.body.xs.copyWith(
                            color: tokens.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ] else if (_loading && begin == null) ...[
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(
                    child: AsyncLoadingIndicator(
                      label: '正在加载插件认证状态…',
                      showLabel: true,
                    ),
                  ),
                ),
              ] else if (begin != null) ...[
                _buildModeBody(context, begin),
                if (_statusMessage != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _statusMessage!,
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  if (activeVault != null && activeVault.configured) ...[
                    SaButton.custom(
                      key: const Key('shell.plugins.auth.logoutButton'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: _loading ? null : _logout,
                      child: Text(
                        '清除登录态',
                        style: TextStyle(color: tokens.dangerText),
                      ),
                    ),
                  ],
                  const Spacer(),
                  SaButton.custom(
                    variant: _completed
                        ? SaButtonVariant.primary
                        : SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: () => Navigator.of(context).pop(_completed),
                    child: Text(_completed ? '完成' : '关闭'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildModeBody(BuildContext context, IntegrationAuthBeginView begin) {
    final theme = context.theme;
    final tokens = context.visualTokens;

    if (begin.mode == 'device_code') {
      final url = begin.verificationUrlComplete ?? begin.verificationUrl ?? '';
      final code = begin.userCode ?? '';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: tokens.softCard,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '请在授权页面输入以下设备码',
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        code,
                        style: buildMonoTextStyle(
                          base: theme.typography.body.lg,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.5,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                    SaButton.custom(
                      key: const Key('shell.plugins.auth.copyCode'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: code));
                        ActionToastScope.maybeOf(context)?.showInfo('已复制设备码');
                      },
                      leading: const Icon(LucideIcons.copy, size: 12),
                      child: const Text('复制'),
                    ),
                  ],
                ),
                if (url.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    url,
                    style: buildMonoTextStyle(
                      base: theme.typography.body.xs,
                      color: tokens.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (url.isNotEmpty)
                SaButton.custom(
                  key: const Key('shell.plugins.auth.openBrowserButton'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => _openUrl(url),
                  leading: const Icon(LucideIcons.externalLink, size: 12),
                  child: const Text('打开浏览器授权'),
                ),
              SaButton.custom(
                key: const Key('shell.plugins.auth.pollButton'),
                variant: SaButtonVariant.primary,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: _loading ? null : _pollStatus,
                leading: const Icon(LucideIcons.refreshCw, size: 12),
                child: Text(_loading ? '检查中…' : '检查授权状态'),
              ),
            ],
          ),
        ],
      );
    }

    if (begin.mode == 'browser_redirect') {
      final url = begin.authorizationUrl ?? '';
      final redirectUri = begin.redirectUri;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: tokens.softCard,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '点击下方按钮在浏览器完成 OAuth 授权，授权结果将自动回传给 Hub。',
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.textSecondary,
                  ),
                ),
                if (url.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  SelectableText(
                    url,
                    style: buildMonoTextStyle(
                      base: theme.typography.body.xs,
                      color: tokens.textPrimary,
                    ),
                  ),
                ],
                if (redirectUri != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    '回调地址：$redirectUri',
                    style: buildMonoTextStyle(
                      base: theme.typography.body.xs,
                      color: tokens.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (url.isNotEmpty)
                SaButton.custom(
                  key: const Key('shell.plugins.auth.openBrowserButton'),
                  variant: SaButtonVariant.primary,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => _openUrl(url),
                  leading: const Icon(LucideIcons.externalLink, size: 12),
                  child: const Text('打开浏览器授权'),
                ),
              SaButton.custom(
                key: const Key('shell.plugins.auth.pollButton'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: _loading ? null : _pollStatus,
                leading: const Icon(LucideIcons.refreshCw, size: 12),
                child: Text(_loading ? '检查中…' : '检查授权状态'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: SaButton.custom(
              key: const Key('shell.plugins.auth.manualToggle'),
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: () => setState(() => _manualOpen = !_manualOpen),
              child: Text(_manualOpen ? '收起手动输入授权码' : '无法自动回调？手动输入授权码'),
            ),
          ),
          AnimatedDisclosure(
            expanded: _manualOpen,
            builder: (_) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 6),
                SaTextField(
                  key: const Key('shell.plugins.auth.manualCodeField'),
                  controller: _manualCodeCtrl,
                  labelWidget: const Text('授权码 (code)'),
                  hint: '粘贴回调 URL 中的 code 参数',
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: SaButton.custom(
                    key: const Key('shell.plugins.auth.manualCompleteButton'),
                    variant: SaButtonVariant.primary,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: _loading ? null : _submitManualCode,
                    child: const Text('提交授权码'),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    final cmd = begin.loginCommand ?? widget.plugin?.authLoginCommand ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tokens.softCard,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.plugin?.authDescription ??
                    '请在终端运行以下命令完成外部 CLI 授权，完成后点击「重新检测连接」。',
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textSecondary,
                ),
              ),
              if (cmd.isNotEmpty) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        cmd,
                        style: buildMonoTextStyle(
                          base: theme.typography.body.xs,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                    AppIconButton(
                      semanticLabel: '复制登录命令',
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      onPress: () {
                        Clipboard.setData(ClipboardData(text: cmd));
                        ActionToastScope.maybeOf(context)?.showInfo('已复制登录命令');
                      },
                      child: const Icon(LucideIcons.copy, size: 12),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: SaButton.custom(
            key: const Key('shell.plugins.auth.recheckButton'),
            variant: SaButtonVariant.primary,
            size: SaButtonSize.xs,
            mainAxisSize: MainAxisSize.min,
            onPressed: () {
              final gov = context.read<GovernanceBloc>();
              gov.add(GovernanceIntegrationsSynced(id: widget.integration.id));
              gov.add(GovernanceIntegrationTested(id: widget.integration.id));
              Navigator.of(context).pop(false);
            },
            leading: const Icon(LucideIcons.refreshCw, size: 12),
            child: const Text('重新检测连接'),
          ),
        ),
      ],
    );
  }
}
