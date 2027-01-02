import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../core/config/app_defaults.dart';
import '../core/local_hub/local_hub_models.dart';
import '../core/theme/app_material_theme.dart';
import '../core/theme/app_visual_tokens.dart';
import '../core/platform/deep_link_port.dart';
import '../core/platform/desktop_notifications.dart';
import '../core/platform/image_picker.dart';
import '../core/platform/macos_window_chrome.dart';
import '../core/platform/system_fonts.dart';
import '../core/models/connection_models.dart';
import '../features/connect/ui/connect_view.dart';
import '../features/connect/state/connection_bloc.dart';
import '../features/governance/state/governance_bloc.dart';
import '../features/insights/state/insights_bloc.dart';
import '../features/main_session/state/main_session_bloc.dart';
import '../features/plans/state/plans_bloc.dart';
import '../features/preview/state/preview_session_registry.dart';
import '../features/shell/ui/lobe_shell_view.dart';
import '../features/shell/state/right_dock_cubit.dart';
import '../features/terminal/state/terminal_session_registry.dart';
import '../features/shell/state/shell_layout_cubit.dart';
import '../core/widgets/app_icon_button.dart';
import '../core/widgets/live_status_region.dart';
import '../core/widgets/person_source_avatar.dart';
import '../features/tickets/state/external_issues_cubit.dart';
import '../features/tickets/state/ticket_board_cubit.dart';
import '../features/tickets/state/ticket_detail_bloc.dart';

class SuperAgentGuiApp extends StatefulWidget {
  final ConnectionBloc connectionBloc;
  final ShellLayoutCubit? layoutCubit;

  /// Defaults to one following [connectionBloc].
  final GovernanceBloc? governanceBloc;

  /// Defaults to one following [connectionBloc].
  final InsightsBloc? insightsBloc;

  /// Defaults to one following [connectionBloc].
  final TicketBoardCubit? ticketBoardCubit;

  /// Defaults to one following [connectionBloc] and the provided board, with
  /// its poll off.
  final TicketDetailBloc? ticketDetailBloc;

  /// Defaults to one following [connectionBloc], the provided board and
  /// detail bloc, with its poll off.
  final MainSessionBloc? mainSessionBloc;

  /// Defaults to one following [connectionBloc].
  final PlansBloc? plansBloc;

  /// Poll interval for the default [PlansBloc]; null keeps its catch-up poll
  /// off (tests, since a periodic timer never lets `pumpAndSettle` return).
  final Duration? plansPollInterval;

  /// Relaxed catch-up poll interval for the default [PlansBloc] when the
  /// WebSocket is connected.
  final Duration? plansConnectedPollInterval;

  /// Defaults to one following [connectionBloc].
  final RightDockCubit? rightDockCubit;
  final TerminalSessionRegistry? terminalSessionRegistry;
  final PreviewSessionRegistry? previewSessionRegistry;
  final ImagePickerPort? imagePicker;
  final DesktopNotificationsPort? desktopNotifications;
  final DeepLinkPort? deepLinks;

  const SuperAgentGuiApp({
    required this.connectionBloc,
    this.layoutCubit,
    this.governanceBloc,
    this.insightsBloc,
    this.ticketBoardCubit,
    this.ticketDetailBloc,
    this.mainSessionBloc,
    this.plansBloc,
    this.plansPollInterval,
    this.plansConnectedPollInterval,
    this.rightDockCubit,
    this.terminalSessionRegistry,
    this.previewSessionRegistry,
    this.imagePicker,
    this.desktopNotifications,
    this.deepLinks,
    super.key,
  });

  @override
  State<SuperAgentGuiApp> createState() => _SuperAgentGuiAppState();
}

class _SuperAgentGuiAppState extends State<SuperAgentGuiApp> {
  TerminalSessionRegistry? _ownedTerminalRegistry;
  PreviewSessionRegistry? _ownedPreviewRegistry;
  DesktopNotificationsPort? _ownedDesktopNotifications;
  DeepLinkPort? _ownedDeepLinks;
  final WindowFocusTracker _windowFocus = WindowFocusTracker();
  AppLifecycleListener? _lifecycleListener;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onStateChange: _handleAppLifecycleStateChange,
    );
  }

  void _handleAppLifecycleStateChange(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _windowFocus.setFocused(true);
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _windowFocus.setFocused(false);
    }

    final bloc = widget.connectionBloc;
    if (bloc.isClosed) return;
    switch (state) {
      case AppLifecycleState.resumed:
        bloc.add(const ConnectionLifecycleChanged(isForeground: true));
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        bloc.add(const ConnectionLifecycleChanged(isForeground: false));
      case AppLifecycleState.inactive:
        // Keep Hub polling and health checks alive while the desktop window is
        // merely unfocused (e.g. user switched to an editor or terminal);
        // `_windowFocus` already marks the window unfocused for OS banners.
        break;
    }
  }

  DesktopNotificationsPort _resolveDesktopNotifications() {
    final injected = widget.desktopNotifications;
    if (injected != null) return injected;
    return _ownedDesktopNotifications ??= createDesktopNotificationsPort();
  }

  DeepLinkPort _resolveDeepLinks() {
    final injected = widget.deepLinks;
    if (injected != null) return injected;
    return _ownedDeepLinks ??= createDeepLinkPort();
  }

  TerminalSessionRegistry _resolveTerminalRegistry() {
    final injected = widget.terminalSessionRegistry;
    if (injected != null) return injected;
    return _ownedTerminalRegistry ??= TerminalSessionRegistry(
      connection: widget.connectionBloc,
      reconnectDelay: AppDefaults.defaultTerminalReconnectDelay,
      reconnectMaxDelay: AppDefaults.defaultTerminalReconnectMaxDelay,
      reconnectMaxAttempts: AppDefaults.defaultTerminalReconnectMaxAttempts,
    );
  }

  PreviewSessionRegistry _resolvePreviewRegistry() {
    final injected = widget.previewSessionRegistry;
    if (injected != null) return injected;
    return _ownedPreviewRegistry ??= PreviewSessionRegistry(
      connection: widget.connectionBloc,
    );
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    _lifecycleListener = null;
    _ownedDesktopNotifications?.dispose();
    _ownedDesktopNotifications = null;
    _ownedDeepLinks?.dispose();
    _ownedDeepLinks = null;
    _ownedTerminalRegistry?.dispose();
    _ownedTerminalRegistry = null;
    _ownedPreviewRegistry?.dispose();
    _ownedPreviewRegistry = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final connectionBloc = widget.connectionBloc;
    final terminalRegistry = _resolveTerminalRegistry();
    final previewRegistry = _resolvePreviewRegistry();
    final desktopNotifications = _resolveDesktopNotifications();
    final deepLinks = _resolveDeepLinks();
    return MultiBlocProvider(
      providers: [
        BlocProvider<ConnectionBloc>.value(value: connectionBloc),
        // Not lazy: they must follow the connection from the first connect,
        // before any view reads them. Order matters: each default reads the
        // providers above it.
        BlocProvider<TicketBoardCubit>(
          lazy: false,
          create: (_) =>
              widget.ticketBoardCubit ??
              TicketBoardCubit(connection: connectionBloc),
        ),
        BlocProvider<ExternalIssuesCubit>(
          lazy: true,
          create: (_) => ExternalIssuesCubit(connection: connectionBloc),
        ),
        BlocProvider<TicketDetailBloc>(
          lazy: false,
          create: (context) =>
              widget.ticketDetailBloc ??
              TicketDetailBloc(
                connection: connectionBloc,
                board: context.read<TicketBoardCubit>(),
              ),
        ),
        BlocProvider<MainSessionBloc>(
          lazy: false,
          create: (context) =>
              widget.mainSessionBloc ??
              MainSessionBloc(
                connection: connectionBloc,
                board: context.read<TicketBoardCubit>(),
                detail: context.read<TicketDetailBloc>(),
              ),
        ),
        BlocProvider<GovernanceBloc>(
          lazy: false,
          create: (_) =>
              widget.governanceBloc ??
              GovernanceBloc(connection: connectionBloc),
        ),
        BlocProvider<InsightsBloc>(
          lazy: false,
          create: (_) =>
              widget.insightsBloc ?? InsightsBloc(connection: connectionBloc),
        ),
        BlocProvider<PlansBloc>(
          lazy: false,
          create: (_) =>
              widget.plansBloc ??
              PlansBloc(
                connection: connectionBloc,
                pollInterval: widget.plansPollInterval,
                connectedPollInterval: widget.plansConnectedPollInterval,
              ),
        ),
        RepositoryProvider<TerminalSessionRegistry>.value(
          value: terminalRegistry,
        ),
        RepositoryProvider<PreviewSessionRegistry>.value(
          value: previewRegistry,
        ),
        RepositoryProvider<ImagePickerPort>.value(
          value: widget.imagePicker ?? const FileSelectorImagePickerPort(),
        ),
        RepositoryProvider<DesktopNotificationsPort>.value(
          value: desktopNotifications,
        ),
        RepositoryProvider<DeepLinkPort>.value(value: deepLinks),
        RepositoryProvider<WindowFocusTracker>.value(value: _windowFocus),
        BlocProvider<RightDockCubit>(
          lazy: false,
          create: (context) {
            final terminalRegistry = context.read<TerminalSessionRegistry>();
            final previewRegistry = context.read<PreviewSessionRegistry>();
            return widget.rightDockCubit ??
                RightDockCubit(
                  connection: connectionBloc,
                  onTabClosed: (tab) {
                    terminalRegistry.disposeTabById(tab.id);
                    previewRegistry.disposeTabById(tab.id);
                  },
                  onReset: (tabs) {
                    final ids = tabs.map((t) => t.id).toList();
                    terminalRegistry.disposeAllByIds(ids);
                    previewRegistry.disposeAllByIds(ids);
                  },
                );
          },
        ),
        BlocProvider<ShellLayoutCubit>(
          create: (_) =>
              widget.layoutCubit ??
              ShellLayoutCubit(storage: connectionBloc.uiPreferencesStorage),
        ),
      ],
      child: BlocBuilder<ShellLayoutCubit, ShellLayoutState>(
        buildWhen: (prev, curr) =>
            prev.darkModeOverride != curr.darkModeOverride,
        builder: (context, layout) {
          final platformBrightness =
              MediaQuery.maybePlatformBrightnessOf(context) ??
              WidgetsBinding.instance.platformDispatcher.platformBrightness;
          final isDark = layout.isDarkFor(platformBrightness);
          final fTheme = isDark
              ? systemCjkDarkDesktopTheme
              : systemCjkLightDesktopTheme;
          final saTokens = isDark ? SaTokens.dark : SaTokens.light;
          return MaterialApp(
            title: _appTitle,
            debugShowCheckedModeBanner: false,
            theme: buildAppMaterialTheme(fTheme),
            locale: const Locale('zh', 'CN'),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
            ],
            supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
            builder: (context, child) => SaTheme(
              data: saTokens,
              child: DefaultTextHeightBehavior(
                textHeightBehavior: SaTypography.textHeightBehavior,
                child: AppTheme(
                  data: fTheme,
                  child:
                      BlocSelector<
                        GovernanceBloc,
                        GovernanceState,
                        _SourceDisplaySnapshot
                      >(
                        selector: _selectSourceDisplaySnapshot,
                        builder: (context, snapshot) => SourceDisplayScope(
                          sources: snapshot.sources,
                          child: child ?? const SizedBox.shrink(),
                        ),
                      ),
                ),
              ),
            ),
            home: BlocBuilder<ConnectionBloc, HubConnectionState>(
              buildWhen: _shouldRebuildRootHome,
              builder: (context, conn) {
                final titleColor = context.visualTokens.actionBg;
                if (conn.isConnected && !conn.switchingHub) {
                  return const LobeShellView();
                }
                if (conn.localHubSupported &&
                    (conn.mode == HubConnectionMode.local ||
                        conn.switchingHub) &&
                    (conn.isLocalBootstrapping ||
                        conn.localBootstrapStage ==
                            LocalHubBootstrapStage.needsInit ||
                        conn.localBootstrapStage ==
                            LocalHubBootstrapStage.failed)) {
                  return Title(
                    title: _formatPageTitle(
                      _localHubBootstrapPageTitle(conn.localBootstrapStage),
                    ),
                    color: titleColor,
                    child: _LocalHubBootstrapView(conn: conn),
                  );
                }
                if (!conn.switchingHub &&
                    conn.phase == HubConnectionPhase.connecting &&
                    conn.hubUrl.trim().isNotEmpty &&
                    conn.token.trim().isNotEmpty) {
                  return Title(
                    title: _formatPageTitle('正在连接工作台'),
                    color: titleColor,
                    child: _AutoConnectingView(hubUrl: conn.hubUrl),
                  );
                }
                return Title(
                  title: _formatPageTitle('连接工作台'),
                  color: titleColor,
                  child: const ConnectView(),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

const String _appTitle = 'SuperAgent';

class _SourceDisplaySnapshot {
  final Map<String, SourceDisplayMeta> sources;

  const _SourceDisplaySnapshot(this.sources);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _SourceDisplaySnapshot) return false;
    return mapEquals(sources, other.sources);
  }

  @override
  int get hashCode => Object.hashAllUnordered(
    sources.entries.map((e) => Object.hash(e.key, e.value)),
  );
}

_SourceDisplaySnapshot _selectSourceDisplaySnapshot(GovernanceState gov) {
  final summarySources = gov.summaryPluginSources;
  if (summarySources != null) {
    if (summarySources.isEmpty) {
      return const _SourceDisplaySnapshot(<String, SourceDisplayMeta>{});
    }
    final out = <String, SourceDisplayMeta>{};
    for (final entry in summarySources) {
      final src = entry.source.toLowerCase();
      if (src.isEmpty) continue;
      out[src] = SourceDisplayMeta(
        source: src,
        label: entry.label,
        avatar: entry.avatar,
        accentColorHex: entry.accentColorHex,
        humanChannel: entry.humanChannel,
        integrationId: entry.integrationId,
      );
    }
    return _SourceDisplaySnapshot(out);
  }
  Map<String, SourceDisplayMeta>? out;
  for (final intg in gov.integrations) {
    if (intg.isPlugin) {
      final src = intg.pluginSourceName?.toLowerCase();
      if (src == null || src.isEmpty) continue;
      final display = intg.effectiveDisplay;
      (out ??= <String, SourceDisplayMeta>{})[src] = SourceDisplayMeta(
        source: src,
        label: display?.label ?? intg.name,
        avatar: display?.avatar,
        accentColorHex: display?.accentColor,
        humanChannel: intg.status.pluginMeta?.humanChannel,
        integrationId: intg.id,
      );
    }
  }
  if (out == null) {
    return const _SourceDisplaySnapshot(<String, SourceDisplayMeta>{});
  }
  return _SourceDisplaySnapshot(out);
}

enum _RootHomeRoute { shell, localBootstrap, autoConnecting, connect }

_RootHomeRoute _resolveRootHomeRoute(HubConnectionState conn) {
  if (conn.isConnected && !conn.switchingHub) {
    return _RootHomeRoute.shell;
  }
  if (conn.localHubSupported &&
      (conn.mode == HubConnectionMode.local || conn.switchingHub) &&
      (conn.isLocalBootstrapping ||
          conn.localBootstrapStage == LocalHubBootstrapStage.needsInit ||
          conn.localBootstrapStage == LocalHubBootstrapStage.failed)) {
    return _RootHomeRoute.localBootstrap;
  }
  if (!conn.switchingHub &&
      conn.phase == HubConnectionPhase.connecting &&
      conn.hubUrl.trim().isNotEmpty &&
      conn.token.trim().isNotEmpty) {
    return _RootHomeRoute.autoConnecting;
  }
  return _RootHomeRoute.connect;
}

bool _shouldRebuildRootHome(HubConnectionState prev, HubConnectionState curr) {
  final prevRoute = _resolveRootHomeRoute(prev);
  final currRoute = _resolveRootHomeRoute(curr);
  if (prevRoute != currRoute) return true;
  return switch (currRoute) {
    _RootHomeRoute.shell || _RootHomeRoute.connect => false,
    _RootHomeRoute.autoConnecting => prev.hubUrl != curr.hubUrl,
    _RootHomeRoute.localBootstrap =>
      prev.localBootstrapStage != curr.localBootstrapStage ||
          prev.localFailureKind != curr.localFailureKind ||
          prev.canCancelSwitch != curr.canCancelSwitch ||
          prev.localInspection?.dataDir != curr.localInspection?.dataDir ||
          prev.errorMessage != curr.errorMessage ||
          prev.localLogTail != curr.localLogTail ||
          prev.localLogFile != curr.localLogFile ||
          prev.hubUrl != curr.hubUrl,
  };
}

String _formatPageTitle(String viewTitle) {
  final trimmed = viewTitle.trim();
  if (trimmed.isEmpty) return _appTitle;
  return '$trimmed - $_appTitle';
}

String _localHubBootstrapPageTitle(LocalHubBootstrapStage stage) =>
    switch (stage) {
      LocalHubBootstrapStage.checking => '正在检测本机服务',
      LocalHubBootstrapStage.initializing => '正在初始化本机服务',
      LocalHubBootstrapStage.starting => '正在启动本机服务',
      LocalHubBootstrapStage.connecting => '正在连接本机工作台',
      LocalHubBootstrapStage.needsInit => '初始化本机服务',
      LocalHubBootstrapStage.failed => '本机服务启动失败',
      LocalHubBootstrapStage.idle => '正在连接本机服务',
    };

class _AutoConnectingView extends StatelessWidget {
  final String hubUrl;

  const _AutoConnectingView({required this.hubUrl});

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
            const Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: AppVisualTokens.headerHeight,
              child: MacOsWindowDragArea(child: SizedBox.expand()),
            ),
            Center(
              key: const Key('connect.autoReconnecting'),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: Container(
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
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 24,
                          height: 24,
                          child: Center(
                            child: SaSpinner(size: SaSpinnerSize.md),
                          ),
                        ),
                        const SizedBox(height: 14),
                        LiveStatusRegion(
                          label: '正在连接工作台… $hubUrl',
                          kind: LiveStatusKind.status,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '正在连接工作台…',
                                style: theme.typography.body.md.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                hubUrl,
                                style: theme.typography.body.xs.copyWith(
                                  color: theme.colors.mutedForeground,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        SaButton.custom(
                          key: const Key('connect.cancelAutoReconnect'),
                          variant: SaButtonVariant.outline,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: () => context.read<ConnectionBloc>().add(
                            const ConnectionDisconnected(),
                          ),
                          child: const Text('手动切换连接'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LocalHubBootstrapView extends StatefulWidget {
  final HubConnectionState conn;

  const _LocalHubBootstrapView({required this.conn});

  @override
  State<_LocalHubBootstrapView> createState() => _LocalHubBootstrapViewState();
}

class _LocalHubBootstrapViewState extends State<_LocalHubBootstrapView> {
  static final RegExp _digitsOnly = RegExp(r'^\d+$');
  static const String _invalidPortMessage = '请输入 1 到 65535 之间的有效端口号';

  final TextEditingController _portController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _portController.addListener(_onPortChanged);
  }

  void _onPortChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _portController.removeListener(_onPortChanged);
    _portController.dispose();
    super.dispose();
  }

  String? _validateOverridePort() {
    final raw = _portController.text.trim();
    if (raw.isEmpty) return null;
    if (!_digitsOnly.hasMatch(raw)) return _invalidPortMessage;
    final port = int.tryParse(raw);
    if (port == null || port < 1 || port > 65535) return _invalidPortMessage;
    return null;
  }

  int? _parsedOverridePort() {
    final raw = _portController.text.trim();
    if (raw.isEmpty || !_digitsOnly.hasMatch(raw)) return null;
    final port = int.tryParse(raw);
    if (port == null || port < 1 || port > 65535) return null;
    return port;
  }

  void _retryLocalHub({required bool isPortConflict}) {
    if (isPortConflict && _validateOverridePort() != null) return;
    context.read<ConnectionBloc>().add(
      LocalHubConnectRequested(
        portOverride: isPortConflict ? _parsedOverridePort() : null,
      ),
    );
  }

  String _stageTitle(LocalHubBootstrapStage stage) => switch (stage) {
    LocalHubBootstrapStage.checking => '正在检测本机 SuperAgent 服务…',
    LocalHubBootstrapStage.initializing => '正在初始化本机配置与执行器…',
    LocalHubBootstrapStage.starting => '正在启动本机 SuperAgent 服务…',
    LocalHubBootstrapStage.connecting => '正在验证身份并进入工作台…',
    LocalHubBootstrapStage.needsInit => '首次使用：初始化本机 SuperAgent',
    LocalHubBootstrapStage.failed => '无法启动本机 SuperAgent 服务',
    LocalHubBootstrapStage.idle => '正在连接本机服务…',
  };

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final conn = widget.conn;
    final stage = conn.localBootstrapStage;
    final isNeedsInit = stage == LocalHubBootstrapStage.needsInit;
    final isFailed = stage == LocalHubBootstrapStage.failed;
    final isPortConflict =
        conn.localFailureKind == LocalHubFailureKind.portConflict;
    final portError = isPortConflict ? _validateOverridePort() : null;
    final canRetry = !isPortConflict || portError == null;

    return Material(
      type: MaterialType.canvas,
      color: context.visualTokens.canvas,
      child: DecoratedBox(
        decoration: BoxDecoration(color: context.visualTokens.canvas),
        child: Stack(
          children: [
            const Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: AppVisualTokens.headerHeight,
              child: MacOsWindowDragArea(child: SizedBox.expand()),
            ),
            Center(
              key: const Key('connect.localBootstrap'),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Container(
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
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              if (isNeedsInit)
                                const Icon(LucideIcons.sparkles, size: 22)
                              else if (isFailed)
                                Icon(
                                  LucideIcons.triangleAlert,
                                  size: 22,
                                  color: theme.colors.destructive,
                                )
                              else
                                const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: Center(
                                    child: SaSpinner(size: SaSpinnerSize.md),
                                  ),
                                ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: LiveStatusRegion(
                                  label: _stageTitle(stage),
                                  kind: isFailed
                                      ? LiveStatusKind.alert
                                      : LiveStatusKind.status,
                                  child: Text(
                                    _stageTitle(stage),
                                    style: theme.typography.body.md.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                              if (conn.canCancelSwitch)
                                AppIconButton(
                                  key: const Key('connect.cancelSwitchButton'),
                                  semanticLabel: '取消切换',
                                  variant: SaButtonVariant.ghost,
                                  size: SaButtonSize.xs,
                                  onPress: () => context
                                      .read<ConnectionBloc>()
                                      .add(const ConnectionSwitchCancelled()),
                                  child: const Icon(LucideIcons.x, size: 16),
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (isNeedsInit) ...[
                            Text(
                              '未在本机检测到配置文件（${conn.localInspection?.dataDir ?? '~/.superagent'}/hub.yaml）。'
                              '你可以一键初始化本机服务并自动探测已安装的 Agent CLI，或直接连接已有的远程 SuperAgent 服务。',
                              style: theme.typography.body.sm.copyWith(
                                color: theme.colors.mutedForeground,
                              ),
                            ),
                            const SizedBox(height: 20),
                            SaButton.custom(
                              key: const Key('connect.localInitButton'),
                              onPressed: () =>
                                  context.read<ConnectionBloc>().add(
                                    const LocalHubInitializeAndStartRequested(),
                                  ),
                              child: const Text('初始化并启动本机服务'),
                            ),
                            const SizedBox(height: 10),
                            SaButton.custom(
                              key: const Key('connect.switchToRemoteButton'),
                              variant: SaButtonVariant.outline,
                              onPressed: () => context
                                  .read<ConnectionBloc>()
                                  .add(const LocalHubAutoStartCancelled()),
                              child: const Text('连接其他服务'),
                            ),
                          ] else if (isFailed) ...[
                            if (conn.errorMessage != null)
                              Container(
                                key: const Key('connect.localErrorBanner'),
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: context.visualTokens.dangerSurface,
                                  borderRadius: BorderRadius.circular(
                                    AppVisualTokens.radiusMd,
                                  ),
                                ),
                                child: LiveStatusRegion(
                                  label: conn.errorMessage!,
                                  kind: LiveStatusKind.alert,
                                  child: Text(
                                    conn.errorMessage!,
                                    style: theme.typography.body.sm.copyWith(
                                      color: context.visualTokens.dangerText,
                                    ),
                                  ),
                                ),
                              ),
                            if (conn.localLogTail != null &&
                                conn.localLogTail!.trim().isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Container(
                                key: const Key('connect.localLogTail'),
                                constraints: const BoxConstraints(
                                  maxHeight: 160,
                                ),
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: context.visualTokens.codeBg,
                                  borderRadius: BorderRadius.circular(
                                    AppVisualTokens.radiusMd,
                                  ),
                                  border: Border.all(
                                    color: context.visualTokens.hairline,
                                  ),
                                ),
                                child: SingleChildScrollView(
                                  child: SelectableText(
                                    conn.localLogTail!,
                                    style: buildMonoTextStyle(
                                      base: theme.typography.body.xs,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            if (isPortConflict) ...[
                              const SizedBox(height: 12),
                              SaTextField(
                                key: const Key(
                                  'connect.localPortOverrideField',
                                ),
                                controller: _portController,
                                labelWidget: const Text('改用其他本机端口启动（可选）'),
                                hint: '例如 8788',
                                mono: true,
                                errorText: portError,
                                keyboardType: TextInputType.number,
                                textInputAction: TextInputAction.done,
                                onSubmitted: (_) => _retryLocalHub(
                                  isPortConflict: isPortConflict,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '启动成功后将自动保存新端口到 hub.yaml',
                                key: const Key(
                                  'connect.localPortOverrideHelper',
                                ),
                                style: theme.typography.body.xs.copyWith(
                                  color: theme.colors.mutedForeground,
                                ),
                              ),
                            ],
                            const SizedBox(height: 16),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                SaButton.custom(
                                  key: const Key('connect.localRetryButton'),
                                  mainAxisSize: MainAxisSize.min,
                                  onPressed: canRetry
                                      ? () => _retryLocalHub(
                                          isPortConflict: isPortConflict,
                                        )
                                      : null,
                                  child: const Text('重试启动'),
                                ),
                                if (conn.localLogFile != null &&
                                    conn.localLogFile!.isNotEmpty)
                                  SaButton.custom(
                                    key: const Key(
                                      'connect.localOpenLogButton',
                                    ),
                                    variant: SaButtonVariant.outline,
                                    mainAxisSize: MainAxisSize.min,
                                    onPressed: () => context
                                        .read<ConnectionBloc>()
                                        .revealLocalPath(conn.localLogFile!),
                                    child: const Text('查看日志'),
                                  ),
                                SaButton.custom(
                                  key: const Key(
                                    'connect.switchToRemoteButton',
                                  ),
                                  variant: SaButtonVariant.outline,
                                  mainAxisSize: MainAxisSize.min,
                                  onPressed: () => context
                                      .read<ConnectionBloc>()
                                      .add(const LocalHubAutoStartCancelled()),
                                  child: const Text('连接其他服务'),
                                ),
                              ],
                            ),
                          ] else ...[
                            Text(
                              conn.hubUrl,
                              style: theme.typography.body.xs.copyWith(
                                color: theme.colors.mutedForeground,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: SaButton.custom(
                                key: const Key('connect.cancelAutoReconnect'),
                                variant: SaButtonVariant.outline,
                                size: SaButtonSize.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPressed: () => context
                                    .read<ConnectionBloc>()
                                    .add(const LocalHubAutoStartCancelled()),
                                child: const Text('连接其他服务'),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
