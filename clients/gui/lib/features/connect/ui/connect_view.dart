import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/build_info.dart';
import '../../../core/config/app_defaults.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/platform/directory_picker.dart';
import '../../../core/platform/macos_window_chrome.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/async_state_widgets.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/live_status_region.dart';
import '../../../core/widgets/semantic_heading.dart';
import '../state/connection_bloc.dart';

import 'package:superagent_ui/superagent_ui.dart';

class ConnectView extends StatefulWidget {
  /// This GUI's own build identity; injectable so tests can exercise the
  /// mismatch branch without a `--dart-define` build.
  final String guiCommit;
  final bool guiDirty;

  const ConnectView({
    super.key,
    this.guiCommit = kGuiCommit,
    this.guiDirty = kGuiDirty,
  });

  @override
  State<ConnectView> createState() => _ConnectViewState();
}

class _ConnectViewState extends State<ConnectView> {
  late final TextEditingController _hubUrlController;
  late final TextEditingController _tokenController;
  late final TextEditingController _profileNameController;
  final FocusNode _tokenFocusNode = FocusNode();
  late HubConnectionMode _selectedMode;

  @override
  void initState() {
    super.initState();
    final conn = context.read<ConnectionBloc>().state;
    _selectedMode = conn.localHubSupported
        ? conn.mode
        : HubConnectionMode.remote;
    final isolateRemoteForm =
        conn.localHubSupported &&
        (conn.mode == HubConnectionMode.local ||
            (!conn.isConnected &&
                conn.token.isEmpty &&
                NativeDirectoryPicker.isLoopbackHubUrl(conn.hubUrl)));
    _hubUrlController = TextEditingController(
      text: isolateRemoteForm ? '' : conn.hubUrl,
    );
    _tokenController = TextEditingController(
      text: isolateRemoteForm ? '' : conn.token,
    );
    _profileNameController = TextEditingController();
    // Show which Hub this page would talk to before the user commits to a token.
    context.read<ConnectionBloc>().add(const ConnectionHubBuildProbed());
  }

  @override
  void dispose() {
    _hubUrlController.dispose();
    _tokenController.dispose();
    _profileNameController.dispose();
    _tokenFocusNode.dispose();
    super.dispose();
  }

  void _switchToLocalTab() {
    setState(() => _selectedMode = HubConnectionMode.local);
    context.read<ConnectionBloc>().add(const LocalHubStatusInspected());
  }

  void _submitRemote() {
    final normalized = normalizeHubUrl(_hubUrlController.text);
    if (normalized.isNotEmpty && normalized != _hubUrlController.text) {
      _hubUrlController.text = normalized;
    }
    context.read<ConnectionBloc>().add(
      ConnectionRequested(
        hubUrl: normalized,
        token: _tokenController.text,
        mode: HubConnectionMode.remote,
        profileName: _profileNameController.text.trim().isEmpty
            ? null
            : _profileNameController.text.trim(),
      ),
    );
  }

  void _connectSavedProfile(HubProfile profile) {
    _hubUrlController.text = profile.hubUrl;
    _tokenController.text = profile.token;
    _profileNameController.text = profile.name;
    context.read<ConnectionBloc>().add(
      ConnectionRequested(
        hubUrl: profile.hubUrl,
        token: profile.token,
        mode: HubConnectionMode.remote,
        profileName: profile.name,
      ),
    );
  }

  Future<void> _confirmRemoveProfile(HubProfile profile) async {
    final bloc = context.read<ConnectionBloc>();
    final ok = await showConfirmActionDialog(
      context,
      title: '删除已保存连接「${profile.name}」？',
      description: '地址：${profile.hubUrl}\n删除后将从本地移除该服务的连接配置与访问令牌，不会影响远端服务本身。',
      confirmLabel: '确认删除',
      destructive: true,
    );
    if (!ok || !mounted) return;
    bloc.add(ConnectionProfileRemoved(profile.id));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return Material(
      type: MaterialType.canvas,
      color: context.visualTokens.canvas,
      child: DecoratedBox(
        decoration: BoxDecoration(color: context.visualTokens.canvas),
        child: Stack(
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: AppVisualTokens.headerHeight,
              child: MacOsWindowDragArea(child: const SizedBox.expand()),
            ),
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: BlocBuilder<ConnectionBloc, HubConnectionState>(
                    builder: (context, state) {
                      final connecting =
                          state.phase == HubConnectionPhase.connecting ||
                          state.switchConnecting;
                      final showLocalMode =
                          state.localHubSupported &&
                          _selectedMode == HubConnectionMode.local;

                      return Container(
                        decoration: BoxDecoration(
                          color: context.visualTokens.elevated,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXl,
                          ),
                          border: Border.all(
                            color: context.visualTokens.borderSubtle,
                          ),
                          boxShadow: context.visualTokens.floatingShadow,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(28),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  const Icon(LucideIcons.bot, size: 24),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: SemanticHeading(
                                      level: 1,
                                      child: Text(
                                        state.canCancelSwitch
                                            ? '切换 SuperAgent 服务'
                                            : '连接 SuperAgent 工作台',
                                        style: theme.typography.body.lg
                                            .copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                    ),
                                  ),
                                  if (state.canCancelSwitch)
                                    AppIconButton(
                                      key: const Key(
                                        'connect.cancelSwitchButton',
                                      ),
                                      semanticLabel: '取消切换',
                                      variant: SaButtonVariant.ghost,
                                      size: SaButtonSize.xs,
                                      onPress: () =>
                                          context.read<ConnectionBloc>().add(
                                            const ConnectionSwitchCancelled(),
                                          ),
                                      child: const Icon(
                                        LucideIcons.x,
                                        size: 16,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                state.localHubSupported
                                    ? '自动托管本机服务，或连接到其他远程 SuperAgent 实例'
                                    : '输入服务地址与访问令牌（首次使用可在服务端目录运行 superagent init 生成）',
                                style: theme.typography.body.sm.copyWith(
                                  color: theme.colors.mutedForeground,
                                ),
                              ),
                              if (state.localHubSupported) ...[
                                const SizedBox(height: 16),
                                SegmentedPillControl<HubConnectionMode>(
                                  expand: true,
                                  items: const [
                                    SegmentedPillItem<HubConnectionMode>(
                                      value: HubConnectionMode.local,
                                      label: '本机服务',
                                      icon: LucideIcons.laptop,
                                      key: Key('connect.mode.local'),
                                    ),
                                    SegmentedPillItem<HubConnectionMode>(
                                      value: HubConnectionMode.remote,
                                      label: '其他服务',
                                      icon: LucideIcons.globe,
                                      key: Key('connect.mode.remote'),
                                    ),
                                  ],
                                  selected: _selectedMode,
                                  onSelected: connecting
                                      ? (_) {}
                                      : (mode) {
                                          if (mode == HubConnectionMode.local) {
                                            _switchToLocalTab();
                                          } else {
                                            setState(
                                              () => _selectedMode = mode,
                                            );
                                          }
                                        },
                                ),
                              ],
                              const SizedBox(height: 18),
                              if (showLocalMode)
                                _buildLocalPanel(context, state, connecting)
                              else
                                _buildRemotePanel(context, state, connecting),
                              const SizedBox(height: 16),
                              _buildVersionFooter(context, state),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLocalPanel(
    BuildContext context,
    HubConnectionState state,
    bool connecting,
  ) {
    final theme = context.theme;
    final info = state.localInspection;
    final inspecting = info == null;
    final running = info?.running == true;
    final initialized = info?.initialized == true;
    final statusLabel = inspecting
        ? (connecting ? '正在连接本机服务…' : '正在检测本机服务状态…')
        : running
        ? '运行中（${info.hubUrl}）'
        : initialized
        ? '未运行（点击下方按钮自动启动）'
        : '尚未初始化（首次使用将自动生成本机配置）';

    return Column(
      key: const Key('connect.localPanel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: context.visualTokens.card,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
            border: Border.all(color: context.visualTokens.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (inspecting && !connecting)
                AsyncLoadingIndicator(
                  label: statusLabel,
                  size: SaSpinnerSize.sm,
                  dimension: 12,
                  showLabel: true,
                  labelStyle: theme.typography.body.sm.copyWith(
                    fontWeight: FontWeight.w500,
                    color: theme.colors.mutedForeground,
                  ),
                )
              else if (inspecting && connecting)
                LiveStatusRegion(
                  label: statusLabel,
                  kind: LiveStatusKind.status,
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.colors.mutedForeground,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          statusLabel,
                          style: theme.typography.body.sm.copyWith(
                            fontWeight: FontWeight.w500,
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: running
                            ? context.visualTokens.statusSuccess
                            : theme.colors.mutedForeground,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        statusLabel,
                        style: theme.typography.body.sm.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 6),
              Text(
                '数据目录：${info?.dataDir ?? (state.localPreferences.dataDir.isEmpty ? '~/.superagent' : state.localPreferences.dataDir)}',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              ),
              if (info?.cliSource != null) ...[
                const SizedBox(height: 2),
                Text(
                  '启动来源：${info!.cliSource}',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (state.errorMessage != null) ...[
          const SizedBox(height: 14),
          Container(
            key: const Key('connect.errorBanner'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: context.visualTokens.dangerSurface,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            ),
            child: LiveStatusRegion(
              label: state.errorMessage!,
              kind: LiveStatusKind.alert,
              child: Text(
                state.errorMessage!,
                style: theme.typography.body.sm.copyWith(
                  color: context.visualTokens.dangerText,
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 18),
        SaButton.custom(
          key: const Key('connect.localConnectButton'),
          leading: connecting ? const ButtonLoadingSpinner() : null,
          onPressed: (connecting || inspecting)
              ? null
              : () {
                  final bloc = context.read<ConnectionBloc>();
                  if (!initialized && !running) {
                    bloc.add(const LocalHubInitializeAndStartRequested());
                  } else {
                    bloc.add(const LocalHubConnectRequested());
                  }
                },
          child: Text(
            connecting
                ? '正在连接本机服务…'
                : inspecting
                ? '正在检测本机服务…'
                : running
                ? '连接本机服务'
                : (!initialized ? '初始化并启动本机服务' : '启动并连接本机服务'),
          ),
        ),
      ],
    );
  }

  Widget _buildRemotePanel(
    BuildContext context,
    HubConnectionState state,
    bool connecting,
  ) {
    final theme = context.theme;
    final remoteProfiles = state.remoteProfiles;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (remoteProfiles.isNotEmpty) ...[
          Text(
            '已保存的其他服务',
            style: theme.typography.body.xs.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colors.mutedForeground,
            ),
          ),
          const SizedBox(height: 8),
          for (final profile in remoteProfiles) ...[
            Container(
              key: Key('connect.profile.${profile.id}'),
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: context.visualTokens.card,
                border: Border.all(color: context.visualTokens.borderSubtle),
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          profile.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.sm.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          profile.hubUrl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      ],
                    ),
                  ),
                  SaButton.custom(
                    key: Key('connect.profile.use.${profile.id}'),
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: connecting
                        ? null
                        : () => _connectSavedProfile(profile),
                    child: const Text('连接'),
                  ),
                  const SizedBox(width: 4),
                  AppIconButton(
                    key: Key('connect.profile.delete.${profile.id}'),
                    semanticLabel: '删除已保存连接 ${profile.name}',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: connecting
                        ? null
                        : () => _confirmRemoveProfile(profile),
                    child: const Icon(LucideIcons.trash2, size: 13),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          Divider(height: 1, color: context.visualTokens.hairline),
          const SizedBox(height: 14),
        ],
        if (state.localHubSupported) ...[
          SaTextField(
            key: const Key('connect.profileNameField'),
            controller: _profileNameController,
            labelWidget: const Text('服务名称（可选）'),
            hint: '例如：团队测试机 / 云端 Hub',
            enabled: !connecting,
          ),
          const SizedBox(height: 12),
        ],
        SaTextField(
          key: const Key('connect.hubUrlField'),
          controller: _hubUrlController,
          labelWidget: const Text('服务地址'),
          hint: state.localHubSupported
              ? 'https://hub.example.com'
              : AppDefaults.defaultHubUrl,
          enabled: !connecting,
          onSubmitted: (_) => _tokenFocusNode.requestFocus(),
        ),
        if (state.localHubSupported)
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _hubUrlController,
            builder: (context, hubUrlValue, _) {
              final normalized = normalizeHubUrl(hubUrlValue.text);
              final isLoopback =
                  normalized.isNotEmpty &&
                  NativeDirectoryPicker.isLoopbackHubUrl(normalized);
              if (!isLoopback) return const SizedBox.shrink();
              const notice = '检测到本机回环地址，本机服务请在「本机服务」标签页中自动托管连接，避免重复创建远程配置。';
              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Container(
                  key: const Key('connect.remoteLoopbackWarning'),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: context.visualTokens.statusWarningSurface,
                    border: Border.all(
                      color: context.visualTokens.statusWarningBorder,
                    ),
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusMd,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LiveStatusRegion(
                        label: notice,
                        kind: LiveStatusKind.status,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Icon(
                                LucideIcons.triangleAlert,
                                size: 14,
                                color: context.visualTokens.statusWarning,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                notice,
                                style: theme.typography.body.xs.copyWith(
                                  color: context.visualTokens.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: SaButton.custom(
                          key: const Key('connect.switchToLocalTabButton'),
                          variant: SaButtonVariant.outline,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: connecting ? null : _switchToLocalTab,
                          child: const Text('切换至本机服务'),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        const SizedBox(height: 14),
        SaTextField(
          obscureText: true,
          showPasswordToggle: true,
          key: const Key('connect.tokenField'),
          focusNode: _tokenFocusNode,
          controller: _tokenController,
          labelWidget: const Text('访问令牌 (Access Token)'),
          hint: '粘贴访问令牌',
          enabled: !connecting,
          onSubmitted: (_) => _submitRemote(),
        ),
        if (state.localHubSupported) ...[
          const SizedBox(height: 12),
          Row(
            key: const Key('connect.remoteCredentialIsolationNote'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  LucideIcons.shield,
                  size: 14,
                  color: theme.colors.mutedForeground,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '本机服务凭据不会自动填入此处，如需连接本机请切换至「本机服务」',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              ),
            ],
          ),
        ],
        if (state.errorMessage != null) ...[
          const SizedBox(height: 14),
          Container(
            key: const Key('connect.errorBanner'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: context.visualTokens.dangerSurface,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            ),
            child: LiveStatusRegion(
              label: state.errorMessage!,
              kind: LiveStatusKind.alert,
              child: Text(
                state.errorMessage!,
                style: theme.typography.body.sm.copyWith(
                  color: context.visualTokens.dangerText,
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 20),
        SaButton.custom(
          key: const Key('connect.submitButton'),
          leading: connecting ? const ButtonLoadingSpinner() : null,
          onPressed: connecting ? null : _submitRemote,
          child: Text(connecting ? '正在验证身份…' : '连接进入工作台'),
        ),
      ],
    );
  }

  Widget _buildVersionFooter(BuildContext context, HubConnectionState state) {
    final theme = context.theme;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _hubUrlController,
      builder: (context, hubUrlValue, _) {
        // Only a version read from the Hub this page would connect to may be shown.
        final targetUrl = normalizeHubUrl(
          _selectedMode == HubConnectionMode.local
              ? state.hubUrl
              : hubUrlValue.text,
        );
        final hub = state.hubBuildUrl == targetUrl ? state.hubBuild : null;
        final guiLabel = widget.guiCommit.isEmpty
            ? '开发构建'
            : '${_shortCommit(widget.guiCommit)}'
                  '${widget.guiDirty ? '（含未提交改动）' : ''}';
        final hubCommit = hub?.commit;
        final hubLabel = hub == null
            ? '未知'
            : hubCommit == null
            ? '未上报'
            : '${_shortCommit(hubCommit)}${hub.dirty ? '（含未提交改动）' : ''}';
        final mismatch =
            widget.guiCommit.isNotEmpty &&
            hubCommit != null &&
            !_sameCommit(widget.guiCommit, hubCommit);

        return Column(
          key: const Key('connect.versionFooter'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '版本：GUI $guiLabel ↔ Hub $hubLabel',
              key: const Key('connect.versionLine'),
              style: theme.typography.body.xs.copyWith(
                color: theme.colors.mutedForeground,
              ),
            ),
            if (mismatch) ...[
              const SizedBox(height: 4),
              Text(
                'GUI 与 Hub 不是同一个提交',
                key: const Key('connect.versionMismatch'),
                style: theme.typography.body.xs.copyWith(
                  color: context.visualTokens.dangerText,
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

String _shortCommit(String commit) =>
    commit.length <= 7 ? commit : commit.substring(0, 7);

/// Short SHAs are prefixes of full ones, so compare in both directions.
bool _sameCommit(String a, String b) =>
    a == b || a.startsWith(b) || b.startsWith(a);
