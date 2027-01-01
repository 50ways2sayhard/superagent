import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';

import '../../../../core/config/app_defaults.dart';
import '../../../../core/local_hub/local_hub_models.dart';
import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/desktop_notifications.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/ui_labels.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../state/shell_layout_cubit.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../governance/ui/executors/executors_stage.dart';
import '../../../governance/ui/integrations/mcp_stage.dart';
import '../../../governance/ui/integrations/plugins_stage.dart';
import '../../../governance/ui/roles/fleet_stage.dart';
import '../../../governance/ui/stages/main_session_stage.dart';
import '../../../governance/ui/hooks/hooks_stage.dart';
import '../../../governance/ui/projects/projects_stage.dart';
import '../../../governance/ui/shared/governance_unsaved_guard.dart';
import '../../../governance/ui/stages/skills_stage.dart';
import '../../../../core/widgets/app_divider.dart';

import 'package:superagent_ui/superagent_ui.dart';

typedef _SettingsNavItem = ({NavSection section, IconData icon, String label});

const List<_SettingsNavItem> _kWorkspaceSettingsItems = [
  (section: NavSection.projects, icon: LucideIcons.folderGit2, label: '项目管理'),
  (section: NavSection.mainSession, icon: LucideIcons.sparkles, label: '主会话'),
  (section: NavSection.fleet, icon: LucideIcons.users, label: '角色管理'),
];

const List<_SettingsNavItem> _kExtensionsSettingsItems = [
  (section: NavSection.executors, icon: LucideIcons.cpu, label: '本机执行器'),
  (section: NavSection.mcps, icon: LucideIcons.globe, label: 'MCP 工具'),
  (section: NavSection.plugins, icon: LucideIcons.plug, label: '插件'),
  (section: NavSection.skills, icon: LucideIcons.bookOpen, label: '本地技能'),
  (
    section: NavSection.hooks,
    icon: LucideIcons.webhook,
    label: lifecycleHooksLabel,
  ),
];

const List<_SettingsNavItem> _kAppAndHubSettingsItems = [
  (section: NavSection.appearance, icon: LucideIcons.palette, label: '外观'),
  (section: NavSection.notifications, icon: LucideIcons.bell, label: '通知'),
  (section: NavSection.general, icon: LucideIcons.plug, label: '连接与账号'),
  (
    section: NavSection.hubService,
    icon: LucideIcons.serverCog,
    label: '本机服务与策略',
  ),
];

/// Unified settings & administration view consolidating workspace setup,
/// extensions/runtime configuration, and app/Hub preferences.
class SettingsStage extends StatelessWidget {
  final ShellLayoutState layout;
  final HubConnectionState conn;
  final GovernanceState gov;
  final WindowSizeClass sizeClass;
  final ScrollController Function(String slotId) scrollControllerFor;
  final ValueChanged<ProjectView> onStartChatWithProject;

  const SettingsStage({
    super.key,
    required this.layout,
    required this.conn,
    required this.gov,
    required this.sizeClass,
    required this.scrollControllerFor,
    required this.onStartChatWithProject,
  });

  Future<void> _selectSection(
    BuildContext context,
    NavSection activeSection,
    NavSection target,
  ) async {
    if (activeSection == target) return;
    final proceed = await confirmDiscardBeforeGovernanceNavigation(context);
    if (!proceed || !context.mounted) return;
    context.read<ShellLayoutCubit>().selectSection(target);
  }

  @override
  Widget build(BuildContext context) {
    final activeSection = layout.section.isSettings
        ? layout.section
        : layout.lastSettingsSection;

    final body = switch (activeSection) {
      NavSection.projects => ProjectsStage(
        conn: conn,
        gov: gov,
        scrollController: scrollControllerFor('shell.scroll.projects'),
        onStartChat: onStartChatWithProject,
      ),
      NavSection.mainSession => MainSessionStage(
        conn: conn,
        gov: gov,
        scrollController: scrollControllerFor('shell.scroll.mainSession'),
      ),
      NavSection.fleet => FleetStage(
        conn: conn,
        gov: gov,
        scrollController: scrollControllerFor('shell.scroll.fleet'),
      ),
      NavSection.executors => ExecutorsStage(
        conn: conn,
        gov: gov,
        scrollController: scrollControllerFor('shell.scroll.executors'),
      ),
      NavSection.mcps => McpStage(
        conn: conn,
        gov: gov,
        scrollController: scrollControllerFor('shell.scroll.mcps'),
      ),
      NavSection.plugins => PluginsStage(
        conn: conn,
        gov: gov,
        scrollController: scrollControllerFor('shell.scroll.plugins'),
      ),
      NavSection.skills => SkillsStage(
        conn: conn,
        gov: gov,
        scrollController: scrollControllerFor('shell.scroll.skills'),
      ),
      NavSection.hooks => HooksStage(
        conn: conn,
        gov: gov,
        scrollController: scrollControllerFor('shell.scroll.hooks'),
      ),
      NavSection.appearance => _AppearanceSettingsStage(
        layout: layout,
        scrollController: scrollControllerFor(
          'shell.scroll.appearanceSettings',
        ),
      ),
      NavSection.notifications => _NotificationsSettingsStage(
        layout: layout,
        scrollController: scrollControllerFor(
          'shell.scroll.notificationsSettings',
        ),
      ),
      NavSection.hubService => _HubServiceSettingsStage(
        conn: conn,
        scrollController: scrollControllerFor(
          'shell.scroll.hubServiceSettings',
        ),
      ),
      _ => _AccountConnectionSettingsStage(
        conn: conn,
        scrollController: scrollControllerFor('shell.scroll.generalSettings'),
      ),
    };

    if (sizeClass == WindowSizeClass.compact) {
      return GovernanceEditorGuardHost(
        child: Builder(
          builder: (guardCtx) => Column(
            key: const Key('shell.settingsStage'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                role: SemanticsRole.navigation,
                container: true,
                explicitChildNodes: true,
                label: '设置导航',
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: guardCtx.visualTokens.sidebar,
                    border: Border(
                      bottom: BorderSide(
                        color: guardCtx.saTokens.outlineVariant,
                      ),
                    ),
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final item in [
                          ..._kWorkspaceSettingsItems,
                          ..._kExtensionsSettingsItems,
                          ..._kAppAndHubSettingsItems,
                        ]) ...[
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: _CompactNavPill(
                              key: Key('shell.nav.${item.section.name}'),
                              icon: item.icon,
                              label: item.label,
                              selected: activeSection == item.section,
                              onTap: () => _selectSection(
                                guardCtx,
                                activeSection,
                                item.section,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              Expanded(child: body),
            ],
          ),
        ),
      );
    }

    return GovernanceEditorGuardHost(
      child: Builder(
        builder: (guardCtx) => Row(
          key: const Key('shell.settingsStage'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              role: SemanticsRole.navigation,
              container: true,
              explicitChildNodes: true,
              label: '设置导航',
              child: Container(
                width: 240,
                decoration: BoxDecoration(
                  color: guardCtx.visualTokens.sidebar,
                  border: BorderDirectional(
                    end: BorderSide(color: guardCtx.saTokens.outlineVariant),
                  ),
                ),
                child: ListView(
                  padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  children: [
                    _SettingsNavGroupLabel('工作区'),
                    const SizedBox(height: 4),
                    for (final item in _kWorkspaceSettingsItems)
                      _SettingsNavRow(
                        item: item,
                        selected: activeSection == item.section,
                        onTap: () => _selectSection(
                          guardCtx,
                          activeSection,
                          item.section,
                        ),
                      ),
                    const SizedBox(height: 16),
                    _SettingsNavGroupLabel('扩展与运行'),
                    const SizedBox(height: 4),
                    for (final item in _kExtensionsSettingsItems)
                      _SettingsNavRow(
                        item: item,
                        selected: activeSection == item.section,
                        onTap: () => _selectSection(
                          guardCtx,
                          activeSection,
                          item.section,
                        ),
                      ),
                    const SizedBox(height: 16),
                    _SettingsNavGroupLabel('应用与 Hub'),
                    const SizedBox(height: 4),
                    for (final item in _kAppAndHubSettingsItems)
                      _SettingsNavRow(
                        item: item,
                        selected: activeSection == item.section,
                        onTap: () => _selectSection(
                          guardCtx,
                          activeSection,
                          item.section,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}

class _SettingsNavGroupLabel extends StatelessWidget {
  final String text;

  const _SettingsNavGroupLabel(this.text);

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final sa = context.saTokens;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Text(
        text,
        style: theme.typography.body.xs.copyWith(
          fontSize: 11.5,
          fontWeight: FontWeight.w500,
          color: sa.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _SettingsNavRow extends StatefulWidget {
  final _SettingsNavItem item;
  final bool selected;
  final VoidCallback onTap;

  const _SettingsNavRow({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  @override
  State<_SettingsNavRow> createState() => _SettingsNavRowState();
}

class _SettingsNavRowState extends State<_SettingsNavRow> {
  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final sa = context.saTokens;
    final selected = widget.selected;
    final item = widget.item;
    final radius = BorderRadius.circular(SaTokens.radiusDefault);
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: FocusableInteractiveControl(
        key: Key('shell.nav.${item.section.name}'),
        onTap: widget.onTap,
        selected: selected,
        semanticLabel: item.label,
        borderRadius: radius,
        builder: (context, hovered, focused) {
          return SaAnimatedSurface(
            baseColor: context.visualTokens.sidebar,
            color: selected
                ? sa.surfaceContainer
                : hovered
                ? sa.hoverOverlay
                : null,
            borderWidth: 0,
            borderRadius: radius,
            constraints: const BoxConstraints(minHeight: 34),
            padding: const EdgeInsetsDirectional.fromSTEB(9, 6, 10, 6),
            child: Row(
              children: [
                Icon(
                  item.icon,
                  size: 16,
                  color: selected ? sa.onSurface : sa.onSurfaceVariant,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    item.label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.sm.copyWith(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? sa.onSurface : sa.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 外观设置页：主题配色、等宽字体（含系统字体枚举下拉）与工作台外观开关。
class _AppearanceSettingsStage extends StatefulWidget {
  final ShellLayoutState layout;
  final ScrollController scrollController;

  const _AppearanceSettingsStage({
    required this.layout,
    required this.scrollController,
  });

  @override
  State<_AppearanceSettingsStage> createState() =>
      _AppearanceSettingsStageState();
}

class _AppearanceSettingsStageState extends State<_AppearanceSettingsStage> {
  /// Installed monospace families plus the '' sentinel for 跟随系统默认.
  List<String> _fontOptions = ['', ...monoFontPresets];

  @override
  void initState() {
    super.initState();
    _loadSystemFonts();
  }

  Future<void> _loadSystemFonts() async {
    final fonts = await loadInstalledMonospaceFonts();
    if (!mounted) return;
    setState(() {
      final current = widget.layout.monoFontFamily;
      final merged = <String>[
        '',
        ...fonts,
        if (current != null && current.isNotEmpty && !fonts.contains(current))
          current,
      ];
      // De-duplicate while preserving order.
      final seen = <String>{};
      _fontOptions = [
        for (final f in merged)
          if (seen.add(f)) f,
      ];
    });
  }

  @override
  Widget build(BuildContext context) {
    final layout = widget.layout;
    final theme = context.theme;
    final override = layout.darkModeOverride;

    // Keep the dropdown in sync if the saved family changes externally.
    final current = layout.monoFontFamily;
    if (current != null &&
        current.isNotEmpty &&
        !_fontOptions.contains(current)) {
      _fontOptions = [..._fontOptions, current];
    }

    return StageScrollBody(
      scrollKey: const Key('shell.appearanceSettingsStage'),
      controller: widget.scrollController,
      maxWidth: 760,
      children: [
        const _SettingsSectionHeader(
          '外观主题',
          description: '统一的双模式设计令牌与代码/终端等宽字体配置。',
        ),
        // Row 1: theme mode selector.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: _ResponsiveSettingRow(
            label: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '界面配色方案',
                  style: theme.typography.body.sm.copyWith(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: context.visualTokens.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '默认跟随系统亮暗外观，也可手动固定为浅色或深色模式。',
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 12.5,
                    color: context.visualTokens.textSecondary,
                  ),
                ),
              ],
            ),
            controlBuilder: (context, stacked) => SegmentedPillControl<String>(
              expand: stacked,
              items: const [
                SegmentedPillItem<String>(
                  value: 'system',
                  label: '跟随系统',
                  key: Key('shell.theme.system'),
                ),
                SegmentedPillItem<String>(
                  value: 'light',
                  label: '浅色',
                  icon: LucideIcons.sun,
                  key: Key('shell.theme.light'),
                ),
                SegmentedPillItem<String>(
                  value: 'dark',
                  label: '深色',
                  icon: LucideIcons.moon,
                  key: Key('shell.theme.dark'),
                ),
              ],
              selected: override == null
                  ? 'system'
                  : override
                  ? 'dark'
                  : 'light',
              onSelected: (mode) => context
                  .read<ShellLayoutCubit>()
                  .setThemeOverride(mode == 'system' ? null : mode == 'dark'),
            ),
          ),
        ),
        const AppDivider(),
        // Row 2: monospace font family / size / preview.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '等宽字体（代码与终端）',
                style: theme.typography.body.sm.copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: context.visualTokens.textPrimary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                '统一作用于代码预览、终端与后续 Diff 查看器；选择跟随系统默认使用平台内置等宽字体。',
                style: theme.typography.body.xs.copyWith(
                  fontSize: 12.5,
                  color: context.visualTokens.textSecondary,
                ),
              ),
              const SizedBox(height: 12),
              Semantics(
                label: '等宽字体',
                child: SaSelect<String>(
                  key: const Key('shell.settings.monoFontSelect'),
                  semanticLabel: '等宽字体',
                  placeholder: '选择系统等宽字体',
                  searchable: true,
                  searchHint: '搜索字体…',
                  value: layout.monoFontFamily ?? '',
                  format: (v) => v.isEmpty ? '跟随系统默认' : v,
                  options: [
                    for (final f in _fontOptions)
                      SaSelectOption<String>(
                        value: f,
                        label: f.isEmpty ? '跟随系统默认' : f,
                        labelWidget: Text(
                          f.isEmpty ? '跟随系统默认' : f,
                          style: f.isEmpty
                              ? null
                              : TextStyle(
                                  fontFamily: f,
                                  fontFamilyFallback:
                                      systemCjkFontFamilyFallback,
                                ),
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    context.read<ShellLayoutCubit>().setMonoFontFamily(
                      v.isEmpty ? null : v,
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Text(
                    '字号',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 12.5,
                      color: context.visualTokens.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  AppIconButton(
                    key: const Key('shell.settings.monoFontSizeDecrease'),
                    semanticLabel: '减小等宽字体字号',
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    onPress: layout.monoFontSize > minMonoFontSize
                        ? () => context
                              .read<ShellLayoutCubit>()
                              .setMonoFontSize(layout.monoFontSize - 1)
                        : null,
                    child: const Icon(LucideIcons.minus, size: 13),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      '${layout.monoFontSize.round()} px',
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  AppIconButton(
                    key: const Key('shell.settings.monoFontSizeIncrease'),
                    semanticLabel: '增大等宽字体字号',
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    onPress: layout.monoFontSize < maxMonoFontSize
                        ? () => context
                              .read<ShellLayoutCubit>()
                              .setMonoFontSize(layout.monoFontSize + 1)
                        : null,
                    child: const Icon(LucideIcons.plus, size: 13),
                  ),
                  const SizedBox(width: 8),
                  SaButton.custom(
                    key: const Key('shell.settings.monoFontResetButton'),
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: () =>
                        context.read<ShellLayoutCubit>().resetMonoFont(),
                    child: const Text('重置'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                key: const Key('shell.settings.monoFontPreview'),
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: context.saTokens.codeBg,
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  border: Border.all(color: context.saTokens.outlineVariant),
                ),
                child: Text(
                  'const ok = "中文对齐 0O1lI -> =>";',
                  style: buildMonoTextStyle(
                    fontFamilyOverride: layout.monoFontFamily,
                    fontSize: layout.monoFontSize,
                    height: 1.4,
                    color: theme.colors.foreground,
                  ),
                ),
              ),
            ],
          ),
        ),
        const AppDivider(),
        // Row 3: conversation minimap toggle.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: SaCheckbox(
            key: const Key('shell.settings.minimapSwitch'),
            labelWidget: const Text('对话索引 Minimap'),
            descriptionWidget: const Text('在对话区右侧显示精简消息定位条，方便长会话快速跳转。'),
            value: layout.conversationMinimapEnabled,
            onChanged: (raw) {
              final v = raw ?? false;
              context.read<ShellLayoutCubit>().setConversationMinimapEnabled(v);
            },
          ),
        ),
      ],
    );
  }
}

/// 通知设置页：macOS 通知权限状态、后台桌面横幅开关、程序坞角标计数与测试通知。
class _NotificationsSettingsStage extends StatefulWidget {
  final ShellLayoutState layout;
  final ScrollController scrollController;

  const _NotificationsSettingsStage({
    required this.layout,
    required this.scrollController,
  });

  @override
  State<_NotificationsSettingsStage> createState() =>
      _NotificationsSettingsStageState();
}

class _NotificationsSettingsStageState
    extends State<_NotificationsSettingsStage> {
  NotificationPermissionStatus _permissionStatus =
      NotificationPermissionStatus.unsupported;
  bool _loadingPermission = true;
  bool _sendingTest = false;
  AppLifecycleListener? _lifecycleListener;

  DesktopNotificationsPort _resolvePort(BuildContext context) =>
      context.read<DesktopNotificationsPort?>() ??
      const NoopDesktopNotificationsPort();

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onResume: () {
        if (mounted) {
          unawaited(_refreshPermission());
        }
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_refreshPermission());
      }
    });
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    super.dispose();
  }

  Future<void> _refreshPermission() async {
    final port = _resolvePort(context);
    final status = await port.getPermissionStatus();
    if (!mounted) return;
    setState(() {
      _permissionStatus = status;
      _loadingPermission = false;
    });
  }

  Future<void> _handlePermissionAction() async {
    final port = _resolvePort(context);
    if (_permissionStatus == NotificationPermissionStatus.notDetermined) {
      final updated = await port.requestPermission();
      if (!mounted) return;
      setState(() {
        _permissionStatus = updated;
        _loadingPermission = false;
      });
      return;
    }
    if (port.supportsSystemSettings) {
      await port.openSystemSettings();
      return;
    }
    await _refreshPermission();
  }

  Future<void> _handleSendTestNotification() async {
    if (_sendingTest) return;
    final port = _resolvePort(context);
    final isBrowserStyle =
        kIsWeb ||
        port is WebDesktopNotificationsPort ||
        (port.isSupported && !port.supportsSystemSettings);
    final toast = ActionToastScope.maybeOf(context);
    setState(() => _sendingTest = true);
    try {
      NotificationPermissionStatus status;
      if (isBrowserStyle &&
          _permissionStatus == NotificationPermissionStatus.notDetermined) {
        // Call requestPermission() synchronously in the user gesture turn so
        // browsers with strict transient user activation (e.g. Safari/WebKit)
        // do not ignore the permission prompt.
        status = await port.requestPermission();
        if (!mounted) return;
      } else {
        status = await port.getPermissionStatus();
        if (!mounted) return;
        if (status == NotificationPermissionStatus.notDetermined) {
          status = await port.requestPermission();
          if (!mounted) return;
        }
      }
      setState(() {
        _permissionStatus = status;
        _loadingPermission = false;
      });
      if (!status.isGranted) {
        toast?.showInfo(
          isBrowserStyle ? '当前浏览器不支持或尚未授予浏览器通知权限' : '当前平台不支持或尚未授予系统通知权限',
        );
        return;
      }
      final sent = await port.showNotification(
        DesktopNotificationPayload(
          id: 'superagent.test',
          title: 'SuperAgent · 待你决定',
          subtitle: '测试通知',
          body: isBrowserStyle
              ? '示例通知：浏览器通知投递正常，点击可快速回到当前标签页。'
              : '示例通知：桌面横幅投递正常，点击可快速回到应用。',
          isTest: true,
        ),
      );
      if (!mounted) return;
      if (sent) {
        toast?.showInfo('已发送测试通知');
      } else {
        toast?.showInfo(
          isBrowserStyle ? '当前浏览器不支持或尚未授予浏览器通知权限' : '当前平台不支持或尚未授予系统通知权限',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _sendingTest = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final layout = widget.layout;
    final theme = context.theme;
    final tokens = context.visualTokens;
    final port = _resolvePort(context);
    final isSupported = port.isSupported;
    final supportsSystemSettings = port.supportsSystemSettings;
    final supportsDockBadge = port.supportsDockBadge;
    final isBrowserStyle =
        kIsWeb ||
        port is WebDesktopNotificationsPort ||
        (isSupported && !supportsSystemSettings);
    final fallbackActionLabel = supportsSystemSettings ? '打开系统设置' : '刷新状态';

    final (
      String permissionLabel,
      Color badgeBg,
      Color badgeBorder,
      Color badgeFg,
      String actionLabel,
    ) = switch (_permissionStatus) {
      NotificationPermissionStatus.authorized ||
      NotificationPermissionStatus.provisional => (
        '已授权',
        tokens.statusSuccessSurface,
        tokens.statusSuccessBorder,
        tokens.statusSuccess,
        fallbackActionLabel,
      ),
      NotificationPermissionStatus.denied => (
        '已拒绝',
        tokens.dangerSurface,
        tokens.alertBorder,
        tokens.dangerText,
        fallbackActionLabel,
      ),
      NotificationPermissionStatus.notDetermined => (
        '未授权',
        tokens.statusWarningSurface,
        tokens.statusWarningBorder,
        tokens.statusWarning,
        '请求权限',
      ),
      NotificationPermissionStatus.unsupported => (
        isSupported ? '检测中' : (isBrowserStyle ? '当前浏览器不支持' : '当前平台不支持'),
        tokens.softCard,
        tokens.borderSubtle,
        tokens.textTertiary,
        fallbackActionLabel,
      ),
    };

    final permissionTitle = isBrowserStyle ? '浏览器通知权限' : 'macOS 通知权限';
    final String? permissionHint = isBrowserStyle
        ? (!isSupported
              ? '需要 HTTPS 或 localhost 安全上下文且浏览器支持通知 API。'
              : _loadingPermission
              ? null
              : _permissionStatus == NotificationPermissionStatus.denied
              ? '通知权限已被浏览器阻止，请在浏览器地址栏的站点设置中允许通知后点击“刷新状态”。'
              : _permissionStatus.isGranted
              ? '已授予浏览器通知权限，切换标签页也能收到提醒。'
              : '授予浏览器通知权限后，切换标签页也能收到提醒。')
        : (!isSupported ? '仅支持 macOS 桌面端或支持浏览器通知的 Web 端。' : null);

    return StageScrollBody(
      scrollKey: const Key('shell.notificationsSettingsStage'),
      controller: widget.scrollController,
      maxWidth: 760,
      children: [
        const _SettingsSectionHeader(
          '通知',
          description: '当后台任务完成或需要你决策，且 SuperAgent 处于后台时及时提醒。',
        ),
        // Row 1: Notification permission status + action.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 10,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          permissionTitle,
                          style: theme.typography.body.sm.copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: tokens.textPrimary,
                          ),
                        ),
                        Container(
                          key: const Key(
                            'shell.settings.notificationPermissionBadge',
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: _loadingPermission
                                ? tokens.softCard
                                : badgeBg,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusSm,
                            ),
                            border: Border.all(
                              color: _loadingPermission
                                  ? tokens.borderSubtle
                                  : badgeBorder,
                            ),
                          ),
                          child: Text(
                            _loadingPermission ? '检测中' : permissionLabel,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: _loadingPermission
                                  ? tokens.textTertiary
                                  : badgeFg,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (permissionHint != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        permissionHint,
                        key: const Key(
                          'shell.settings.notificationPermissionHint',
                        ),
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 12.5,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 16),
              SaButton.custom(
                key: const Key('shell.settings.notificationPermissionAction'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.sm,
                mainAxisSize: MainAxisSize.min,
                onPressed: isSupported ? _handlePermissionAction : null,
                child: Text(actionLabel),
              ),
            ],
          ),
        ),
        const AppDivider(),
        // Row 2: Desktop banners when unfocused.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '后台时发送桌面通知',
                      style: theme.typography.body.sm.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      isBrowserStyle
                          ? '当任务或计划需要你输入时发送浏览器通知，点击通知将聚焦当前标签页与对应条目。'
                          : '当任务或计划需要你输入时发送原生 macOS 通知，点击通知将直接聚焦对应条目。',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12.5,
                        color: tokens.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              SaSwitch(
                key: const Key('shell.settings.osNotificationsSwitch'),
                semanticLabel: '后台时发送桌面通知',
                value: layout.osNotificationsEnabled,
                onChanged: (enabled) => context
                    .read<ShellLayoutCubit>()
                    .setOsNotificationsEnabled(enabled),
              ),
            ],
          ),
        ),
        if (supportsDockBadge) ...[
          const AppDivider(),
          // Row 3: Dock icon badge count (macOS only).
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '程序坞图标角标计数',
                        style: theme.typography.body.sm.copyWith(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: tokens.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '在 SuperAgent 程序坞图标上实时同步待你决定的条目数量。',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 12.5,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                SaSwitch(
                  key: const Key('shell.settings.dockBadgeSwitch'),
                  semanticLabel: '程序坞图标角标计数',
                  value: layout.dockBadgeEnabled,
                  onChanged: (enabled) => context
                      .read<ShellLayoutCubit>()
                      .setDockBadgeEnabled(enabled),
                ),
              ],
            ),
          ),
        ],
        const AppDivider(),
        // Row 4: Verify delivery.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: _ResponsiveSettingRow(
            horizontalGap: 16,
            label: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '验证通知投递',
                  style: theme.typography.body.sm.copyWith(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: tokens.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  isBrowserStyle
                      ? '发送一条示例浏览器通知，确认通知横幅正常显示。'
                      : '发送一条示例 macOS 通知，确认桌面横幅正常显示。',
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 12.5,
                    color: tokens.textSecondary,
                  ),
                ),
              ],
            ),
            controlBuilder: (context, stacked) {
              final button = SaButton.custom(
                key: const Key('shell.settings.sendTestNotificationButton'),
                size: SaButtonSize.sm,
                mainAxisSize: MainAxisSize.min,
                onPressed: isSupported && !_sendingTest
                    ? _handleSendTestNotification
                    : null,
                child: const Text('发送测试通知'),
              );
              if (stacked) {
                return Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: button,
                );
              }
              return button;
            },
          ),
        ),
      ],
    );
  }
}

/// 连接与账号设置页：仅包含账号身份、Hub 连接状态与会话控制操作。
class _AccountConnectionSettingsStage extends StatelessWidget {
  final HubConnectionState conn;
  final ScrollController scrollController;

  const _AccountConnectionSettingsStage({
    required this.conn,
    required this.scrollController,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final isAdmin = conn.user?.admin == true;

    return StageScrollBody(
      scrollKey: const Key('shell.generalSettingsStage'),
      controller: scrollController,
      maxWidth: 760,
      children: [
        const _SettingsSectionHeader(
          '账号与 Hub 连接',
          description: '当前控制面身份、连接状态与会话操作。',
        ),
        // Row 1: account + hub status.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                key: const Key('shell.settings.hubStatusDot'),
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: statusToneColors(
                    conn.hubReachable ? StatusTone.live : StatusTone.attention,
                    context.visualTokens,
                  ).color,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          conn.user?.login ?? '未登录',
                          style: theme.typography.body.sm.copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: context.visualTokens.textPrimary,
                          ),
                        ),
                        if (conn.user != null)
                          SaBadge.custom(
                            variant: isAdmin
                                ? SaBadgeVariant.neutral
                                : SaBadgeVariant.outline,
                            child: Text(isAdmin ? '管理员' : '成员'),
                          ),
                        if (conn.localHubSupported)
                          SaBadge.custom(
                            key: const Key('shell.settings.modeBadge'),
                            variant: SaBadgeVariant.outline,
                            child: Text(
                              conn.isLocalMode
                                  ? (conn.localOwnership ==
                                            LocalHubOwnership.managedByClient
                                        ? '本机托管'
                                        : '本机外部实例')
                                  : '远程服务',
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${conn.hubUrl} · ${conn.hubReachable ? "Hub 已连接" : "Hub 连接中断"}',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12.5,
                        color: context.visualTokens.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const AppDivider(),
        // Row 2: connection actions.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (isAdmin && !conn.isPaused)
                SaButton.custom(
                  key: const Key('shell.pauseToggleButton'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.sm,
                  mainAxisSize: MainAxisSize.min,
                  leading: const Icon(LucideIcons.pause, size: 14),
                  onPressed: () async {
                    final bloc = context.read<ConnectionBloc>();
                    final confirmed = await showConfirmActionDialog(
                      context,
                      title: '暂停 Hub 派发与评估？',
                      description: '暂停后，新的任务将不会自动开始评估或派发给执行器，直到管理员点击「恢复运行」。',
                      confirmLabel: '确认暂停',
                      destructive: true,
                    );
                    if (!confirmed) return;
                    bloc.add(const ConnectionPauseToggled());
                  },
                  child: const Text('暂停 Hub 派发'),
                )
              else if (isAdmin && conn.isPaused)
                Text(
                  'Hub 当前已暂停派发（可点击顶部横幅恢复）',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              SaButton.custom(
                key: const Key('shell.switchHubButton'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.sm,
                mainAxisSize: MainAxisSize.min,
                leading: const Icon(LucideIcons.arrowLeftRight, size: 14),
                onPressed: () => context.read<ConnectionBloc>().add(
                  const ConnectionSwitchRequested(),
                ),
                child: const Text('切换服务'),
              ),
              SaButton.custom(
                key: const Key('shell.disconnectButton'),
                variant: SaButtonVariant.destructive,
                size: SaButtonSize.sm,
                mainAxisSize: MainAxisSize.min,
                leading: const Icon(LucideIcons.logOut, size: 14),
                onPressed: () async {
                  final bloc = context.read<ConnectionBloc>();
                  final confirmed = await showConfirmActionDialog(
                    context,
                    title: '断开连接并退出登录？',
                    description: '退出后将清除本机保存的访问凭证，需要重新输入 Token 才能连接当前 Hub。',
                    confirmLabel: '断开连接',
                    destructive: true,
                  );
                  if (!confirmed) return;
                  bloc.add(const ConnectionDisconnected());
                },
                child: const Text('断开连接'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 本机服务与策略设置页：归档策略、对话变更确认模式与本机 SuperAgent 守护进程控制。
class _HubServiceSettingsStage extends StatefulWidget {
  final HubConnectionState conn;
  final ScrollController scrollController;

  const _HubServiceSettingsStage({
    required this.conn,
    required this.scrollController,
  });

  @override
  State<_HubServiceSettingsStage> createState() =>
      _HubServiceSettingsStageState();
}

class _HubServiceSettingsStageState extends State<_HubServiceSettingsStage> {
  static const _autoArchiveOptions = <String, int>{
    '关闭（不自动归档）': 0,
    '3 天后归档': 3,
    '7 天后归档（默认）': 7,
    '14 天后归档': 14,
    '30 天后归档': 30,
  };

  static const _confirmModeOptions = <String, String>{
    '分级确认（推荐）': 'tiered',
    '严格模式（全部需确认）': 'strict',
  };

  int _autoArchiveDays = 7;
  String _controlConfirmMode = 'tiered';
  bool _autoArchiveConfigurable = false;
  bool _savingAutoArchive = false;
  bool _savingConfirmMode = false;
  bool _loadingHubSettings = false;
  bool _loadedHubSettings = false;
  String? _hubSettingsError;
  bool _showAdvancedLocal = false;
  late final TextEditingController _customExeController;

  @override
  void initState() {
    super.initState();
    _customExeController = TextEditingController(
      text: widget.conn.localPreferences.customExecutablePath,
    );
    _loadHubSettings(fromInit: true);
  }

  @override
  void didUpdateWidget(covariant _HubServiceSettingsStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.conn.isConnected &&
        widget.conn.isConnected &&
        !_loadedHubSettings &&
        !_loadingHubSettings) {
      _loadHubSettings();
    }
  }

  @override
  void dispose() {
    _customExeController.dispose();
    super.dispose();
  }

  Future<void> _loadHubSettings({
    bool force = false,
    bool fromInit = false,
  }) async {
    final connBloc = context.read<ConnectionBloc>();
    if (!connBloc.state.isConnected) return;
    if (!force && (_loadedHubSettings || _loadingHubSettings)) return;
    if (fromInit) {
      _loadingHubSettings = true;
      _hubSettingsError = null;
    } else if (mounted) {
      setState(() {
        _loadingHubSettings = true;
        _hubSettingsError = null;
      });
    }
    try {
      final res = await context.read<GovernanceBloc>().fetchHubSettings();
      if (!mounted) return;
      if (res == null) {
        setState(() => _loadingHubSettings = false);
        return;
      }
      setState(() {
        _autoArchiveDays = res.autoArchiveDays;
        _controlConfirmMode = res.controlConfirmMode;
        _autoArchiveConfigurable = res.configurable;
        _loadedHubSettings = true;
        _loadingHubSettings = false;
        _hubSettingsError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingHubSettings = false;
        _hubSettingsError = formatHubError(e, fallbackPrefix: '加载 Hub 设置失败');
      });
    }
  }

  Future<void> _saveAutoArchiveDays(int days) async {
    final connBloc = context.read<ConnectionBloc>();
    if (!connBloc.state.isConnected) return;
    setState(() => _savingAutoArchive = true);
    try {
      final saved = await context.read<GovernanceBloc>().saveHubSettings(
        autoArchiveDays: days,
      );
      if (!mounted || saved == null) return;
      setState(() {
        _autoArchiveDays = saved.autoArchiveDays;
        _savingAutoArchive = false;
      });
      ActionToastScope.maybeOf(context)?.showInfo(
        saved.autoArchiveDays == 0
            ? '已关闭自动归档'
            : '已更新为 ${saved.autoArchiveDays} 天后自动归档',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _savingAutoArchive = false);
      ActionToastScope.maybeOf(context)
          ?.showError(formatHubError(e, fallbackPrefix: '保存自动归档设置失败'));
    }
  }

  Future<void> _saveConfirmMode(String mode) async {
    final connBloc = context.read<ConnectionBloc>();
    if (!connBloc.state.isConnected) return;
    setState(() => _savingConfirmMode = true);
    try {
      final saved = await context.read<GovernanceBloc>().saveHubSettings(
        controlConfirmMode: mode,
      );
      if (!mounted || saved == null) return;
      setState(() {
        _controlConfirmMode = saved.controlConfirmMode;
        _savingConfirmMode = false;
      });
      ActionToastScope.maybeOf(context)?.showInfo(
        saved.controlConfirmMode == 'strict' ? '已开启严格确认模式' : '已切换为分级确认模式',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _savingConfirmMode = false);
      ActionToastScope.maybeOf(context)
          ?.showError(formatHubError(e, fallbackPrefix: '保存确认模式失败'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final conn = widget.conn;
    final scrollController = widget.scrollController;
    final theme = context.theme;
    final isAdmin = conn.user?.admin == true;

    return StageScrollBody(
      scrollKey: const Key('shell.hubServiceSettingsStage'),
      controller: scrollController,
      maxWidth: 760,
      children: [
        const _SettingsSectionHeader(
          '工作台与归档策略',
          description: '单节点 v0.6 控制面归档策略、对话变更确认与本机服务管理。',
        ),
        if (_hubSettingsError != null && !_loadedHubSettings)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: AsyncErrorCard(
              key: const Key('shell.settings.hubSettingsError'),
              title: '加载 Hub 服务设置失败',
              message: _hubSettingsError!,
              inlineAction: true,
              retryButtonKey: const Key('shell.settings.hubSettingsRetry'),
              onRetry: () => _loadHubSettings(force: true),
            ),
          )
        else if (_loadingHubSettings && !_loadedHubSettings)
          Padding(
            key: const Key('shell.settings.hubSettingsLoading'),
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: AsyncLoadingIndicator(
              label: '正在加载 Hub 服务设置…',
              dimension: 16,
              showLabel: true,
              spacing: 10,
              labelStyle: theme.typography.body.xs.copyWith(
                color: context.visualTokens.textSecondary,
              ),
            ),
          )
        else ...[
          // Row 1: auto-archive policy.
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: _ResponsiveSettingRow(
              label: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '已结束工单自动归档',
                    style: theme.typography.body.sm.copyWith(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: context.visualTokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    isAdmin
                        ? '超过指定天数且无新跟进的已结束工单会自动归档，收到回复时自动激活。'
                        : '仅管理员可修改 Hub 自动归档策略（当前：${_autoArchiveDays == 0 ? "已关闭" : "$_autoArchiveDays 天"}）。',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 12.5,
                      color: context.visualTokens.textSecondary,
                    ),
                  ),
                ],
              ),
              controlBuilder: (context, stacked) {
                if (isAdmin && _autoArchiveConfigurable) {
                  return SizedBox(
                    width: stacked ? double.infinity : 180,
                    child: Semantics(
                      label: '已结束工单自动归档周期',
                      child: SaSelect<int>(
                        key: const Key('shell.settings.autoArchiveSelect'),
                        placeholder: '选择归档周期',
                        options: [
                          for (final entry in ({
                            ..._autoArchiveOptions,
                            if (!_autoArchiveOptions.containsValue(
                              _autoArchiveDays,
                            ))
                              '$_autoArchiveDays 天后归档': _autoArchiveDays,
                          }).entries)
                            SaSelectOption<int>(
                              value: entry.value,
                              label: entry.key,
                            ),
                        ],
                        value: _autoArchiveDays,
                        onChangedNullable: (v) {
                          if (!_savingAutoArchive &&
                              v != null &&
                              v != _autoArchiveDays) {
                            _saveAutoArchiveDays(v);
                          }
                        },
                      ),
                    ),
                  );
                }
                final badge = SaBadge.custom(
                  key: const Key('shell.settings.autoArchiveBadge'),
                  variant: SaBadgeVariant.outline,
                  child: Text(
                    _autoArchiveDays == 0 ? '已关闭' : '$_autoArchiveDays 天',
                  ),
                );
                if (stacked) {
                  return Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: badge,
                  );
                }
                return badge;
              },
            ),
          ),
          const AppDivider(),
          // Row 2: control confirm mode.
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: _ResponsiveSettingRow(
              label: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '对话配置变更确认模式',
                    style: theme.typography.body.sm.copyWith(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: context.visualTokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    isAdmin
                        ? '分级确认：低风险可逆变更直接生效并附回执，高风险/删除/终端命令需确认；严格模式：所有对话写入变更均需确认。'
                        : '仅管理员可修改对话配置变更确认模式（当前：${_controlConfirmMode == "strict" ? "严格模式" : "分级确认"}）。',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 12.5,
                      color: context.visualTokens.textSecondary,
                    ),
                  ),
                ],
              ),
              controlBuilder: (context, stacked) {
                if (isAdmin && _autoArchiveConfigurable) {
                  return SizedBox(
                    width: stacked ? double.infinity : 180,
                    child: Semantics(
                      label: '对话配置变更确认模式',
                      child: SaSelect<String>(
                        key: const Key('shell.settings.confirmModeSelect'),
                        placeholder: '选择确认模式',
                        options: [
                          for (final entry in (_confirmModeOptions).entries)
                            SaSelectOption<String>(
                              value: entry.value,
                              label: entry.key,
                            ),
                        ],
                        value: _controlConfirmMode,
                        onChangedNullable: (v) {
                          if (!_savingConfirmMode &&
                              v != null &&
                              v != _controlConfirmMode) {
                            _saveConfirmMode(v);
                          }
                        },
                      ),
                    ),
                  );
                }
                final badge = SaBadge.custom(
                  key: const Key('shell.settings.confirmModeBadge'),
                  variant: SaBadgeVariant.outline,
                  child: Text(
                    _controlConfirmMode == 'strict' ? '严格模式' : '分级确认',
                  ),
                );
                if (stacked) {
                  return Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: badge,
                  );
                }
                return badge;
              },
            ),
          ),
        ],
        if (conn.localHubSupported) ...[
          const SizedBox(height: 28),
          const _SettingsSectionHeader('本机 SuperAgent 服务'),
          _buildLocalHubCard(context, conn),
        ],
      ],
    );
  }

  Widget _buildLocalHubCard(BuildContext context, HubConnectionState conn) {
    final theme = context.theme;
    final info = conn.localInspection;
    final prefs = conn.localPreferences;
    final running =
        info?.running == true || (conn.isLocalMode && conn.hubReachable);
    final isExternal = conn.localOwnership == LocalHubOwnership.external;
    final logFile = conn.localLogFile ?? info?.logFile;

    final statusLabel = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: statusToneColors(
              running ? StatusTone.live : StatusTone.muted,
              context.visualTokens,
            ).color,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                running
                    ? '运行中${info?.pid != null ? ' · PID ${info!.pid}' : ''}'
                    : '未运行',
                style: theme.typography.body.sm.copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: context.visualTokens.textPrimary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                '${info?.hubUrl ?? AppDefaults.defaultHubUrl} · 数据目录：${info?.dataDir ?? (prefs.dataDir.isEmpty ? AppDefaults.defaultDataDirDisplay : prefs.dataDir)}',
                style: theme.typography.body.xs.copyWith(
                  fontSize: 12.5,
                  color: context.visualTokens.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );

    return Column(
      key: const Key('shell.settings.localHubCard'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Row 1: service status.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: logFile != null && logFile.isNotEmpty
              ? _ResponsiveSettingRow(
                  label: statusLabel,
                  controlBuilder: (context, stacked) {
                    final button = SaButton.custom(
                      key: const Key('shell.localHub.openLogButton'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: () => context
                          .read<ConnectionBloc>()
                          .revealLocalPath(logFile),
                      child: const Text('查看日志'),
                    );
                    if (stacked) {
                      return Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: button,
                      );
                    }
                    return button;
                  },
                )
              : statusLabel,
        ),
        const AppDivider(),
        // Row 2: start/stop actions.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SaButton.custom(
                key: const Key('shell.localHub.restartButton'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.sm,
                mainAxisSize: MainAxisSize.min,
                leading: const Icon(LucideIcons.refreshCw, size: 14),
                onPressed: () async {
                  final bloc = context.read<ConnectionBloc>();
                  if (!running) {
                    bloc.add(const LocalHubRestartRequested());
                    return;
                  }
                  final confirmed = await showConfirmActionDialog(
                    context,
                    title: '重启本机 SuperAgent 服务？',
                    description:
                        '重启后，本机正在执行的工单与 Agent 进程将被中断，且与本机 Hub 的连接会短暂断开。',
                    confirmLabel: '确认重启',
                    destructive: true,
                  );
                  if (!confirmed || !context.mounted) return;
                  bloc.add(const LocalHubRestartRequested());
                },
                child: Text(running ? '重启本机服务' : '启动本机服务'),
              ),
              SaButton.custom(
                key: const Key('shell.localHub.stopButton'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.sm,
                mainAxisSize: MainAxisSize.min,
                leading: const Icon(LucideIcons.square, size: 14),
                onPressed: (!running || isExternal)
                    ? null
                    : () async {
                        final bloc = context.read<ConnectionBloc>();
                        final confirmed = await showConfirmActionDialog(
                          context,
                          title: '停止本机 SuperAgent 服务？',
                          description:
                              '停止后，本机正在执行的工单与 Agent 进程将被中断，且与本机 Hub 的连接会断开。',
                          confirmLabel: '确认停止',
                          destructive: true,
                        );
                        if (!confirmed) return;
                        bloc.add(const LocalHubStopRequested());
                      },
                child: const Text('停止本机服务'),
              ),
              if (isExternal)
                Text(
                  '当前实例由外部终端启动，客户端不会代为停止',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
            ],
          ),
        ),
        const AppDivider(),
        // Row 3: auto-start on launch.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: SaCheckbox(
            key: const Key('shell.localHub.autoStartSwitch'),
            labelWidget: const Text('启动客户端时自动启动本机服务'),
            descriptionWidget: const Text('上次使用本机模式时，打开客户端自动检测并拉起本机 Hub。'),
            value: prefs.autoStartOnLaunch,
            onChanged: (raw) {
              final v = raw ?? false;
              context.read<ConnectionBloc>().add(
                LocalHubPreferencesUpdated(
                  prefs.copyWith(autoStartOnLaunch: v),
                ),
              );
            },
          ),
        ),
        const AppDivider(),
        // Row 4: stop-on-quit.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: SaCheckbox(
            key: const Key('shell.localHub.stopOnQuitSwitch'),
            labelWidget: const Text('退出客户端时停止由客户端启动的本机服务'),
            descriptionWidget: const Text(
              '默认关闭：关闭窗口后本机 Hub 继续后台运行，不打断正在执行的异步 Agent 任务。',
            ),
            value: prefs.stopManagedHubOnQuit,
            onChanged: (raw) {
              final v = raw ?? false;
              context.read<ConnectionBloc>().add(
                LocalHubPreferencesUpdated(
                  prefs.copyWith(stopManagedHubOnQuit: v),
                ),
              );
            },
          ),
        ),
        const AppDivider(),
        // Row 5: advanced path settings.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: SaButton.custom(
                  key: const Key('shell.localHub.advancedToggle'),
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () =>
                      setState(() => _showAdvancedLocal = !_showAdvancedLocal),
                  child: Text(_showAdvancedLocal ? '收起高级路径设置' : '高级路径设置'),
                ),
              ),
              AnimatedDisclosure(
                expanded: _showAdvancedLocal,
                builder: (_) => Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: SaTextField(
                          key: const Key('shell.localHub.customExeField'),
                          controller: _customExeController,
                          labelWidget: const Text('自定义 CLI 或仓库路径（留空则自动探测）'),
                          hint: '例如：/opt/homebrew/bin/superagent 或源码根目录',
                        ),
                      ),
                      const SizedBox(width: 8),
                      SaButton.custom(
                        key: const Key('shell.localHub.saveCustomExeButton'),
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () {
                          context.read<ConnectionBloc>().add(
                            LocalHubPreferencesUpdated(
                              prefs.copyWith(
                                customExecutablePath: _customExeController.text
                                    .trim(),
                              ),
                            ),
                          );
                          ActionToastScope.maybeOf(context)
                              ?.showInfo('已保存本机服务路径设置');
                        },
                        child: const Text('保存'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Frameless section header aligned with `.settings-section-head`: 24px w600
/// title, optional muted subtitle, and a crisp 1px `outlineVariant` hairline.
class _SettingsSectionHeader extends StatelessWidget {
  final String title;
  final String? description;

  const _SettingsSectionHeader(this.title, {this.description});

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SemanticHeading(
          level: 2,
          child: Text(
            title,
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w600,
              height: 1.25,
              letterSpacing: -0.36,
              color: sa.onSurface,
            ),
          ),
        ),
        if (description != null && description!.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            description!,
            style: TextStyle(
              fontSize: 13,
              height: 1.45,
              color: sa.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 12),
        Divider(height: 1, thickness: 1, color: sa.outlineVariant),
      ],
    );
  }
}

/// Compact horizontal nav pill used in the settings compact top bar:
/// soft 8px-radius pill (`tokens.active` selected / `tokens.hover` hover).
class _CompactNavPill extends StatefulWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _CompactNavPill({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  State<_CompactNavPill> createState() => _CompactNavPillState();
}

class _CompactNavPillState extends State<_CompactNavPill> {
  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final selected = widget.selected;
    final radius = BorderRadius.circular(SaTokens.radiusSm);
    return FocusableInteractiveControl(
      onTap: widget.onTap,
      selected: selected,
      semanticLabel: widget.label,
      borderRadius: radius,
      builder: (context, hovered, focused) => SaAnimatedSurface(
        baseColor: context.visualTokens.sidebar,
        color: selected
            ? sa.surfaceContainer
            : hovered
            ? sa.hoverOverlay
            : null,
        borderWidth: 0,
        borderRadius: radius,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              widget.icon,
              size: 14,
              color: selected ? sa.onSurface : sa.onSurfaceVariant,
            ),
            const SizedBox(width: 5),
            Text(
              widget.label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? sa.onSurface : sa.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Responsive settings row that places [label] and control side-by-side at
/// widths >= [stackBreakpoint] (480px) and stacks the control below [label]
/// on narrower viewports to prevent cramped labels or horizontal overflow.
class _ResponsiveSettingRow extends StatelessWidget {
  static const double stackBreakpoint = 480.0;

  final Widget label;
  final Widget Function(BuildContext context, bool stacked) controlBuilder;
  final double horizontalGap;

  const _ResponsiveSettingRow({
    required this.label,
    required this.controlBuilder,
    this.horizontalGap = 12.0,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked = constraints.maxWidth < stackBreakpoint;
        final control = controlBuilder(context, stacked);
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [label, const SizedBox(height: 12), control],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: label),
            SizedBox(width: horizontalGap),
            control,
          ],
        );
      },
    );
  }
}
