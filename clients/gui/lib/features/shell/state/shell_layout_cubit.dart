import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Brightness;

import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/platform/system_fonts.dart';
import '../../../core/storage/ui_preferences_storage.dart';
import '../../../core/ui_labels.dart';

enum NavSection {
  workbench('主会话', '主会话与工单'),
  work('任务', '看板与列表'),
  plans('计划', '执行计划与依赖'),
  artifacts('产物', '跨工单与计划交付产物'),
  projects('项目', '工作区与负责人'),
  mainSession('主会话', '主会话调度模型'),
  fleet('角色', '团队角色与协作'),
  executors('执行器', '本机编码 Agent 执行器'),
  skills('技能', '本机加载的 Skills 浏览器'),
  hooks(lifecycleHooksLabel, '计划验收与取消后的清理脚本'),
  decisions('记忆', '长期与计划记忆、团队定论'),
  cron('定时任务', '周期调度与自动执行'),
  observability('健康与用量', '系统健康与用量'),
  appearance('外观', '主题、字体与工作台外观'),
  notifications('通知', '桌面通知与程序坞角标'),
  general('连接与账号', '账号身份与 Hub 连接'),
  hubService('本机服务与策略', '归档策略、确认模式与本机服务'),
  mcps('MCP 工具', '已配置的 MCP 服务'),
  plugins('插件', '已安装的扩展插件');

  final String label;
  final String _subtitle;

  const NavSection(this.label, this._subtitle);

  String get subtitle =>
      this == notifications && kIsWeb ? '浏览器通知与提醒设置' : _subtitle;

  bool get isSettings =>
      this == projects ||
      this == mainSession ||
      this == fleet ||
      this == executors ||
      this == mcps ||
      this == plugins ||
      this == skills ||
      this == hooks ||
      this == appearance ||
      this == notifications ||
      this == general ||
      this == hubService;
}

/// Ordered primary top-level navigation destinations bound to Cmd/Ctrl+1..7.
const List<NavSection> primaryNavSections = <NavSection>[
  NavSection.workbench,
  NavSection.work,
  NavSection.plans,
  NavSection.artifacts,
  NavSection.cron,
  NavSection.decisions,
  NavSection.observability,
];

enum InspectorTab {
  tasks('任务'),
  execution('执行过程'),
  artifacts('产物'),
  context('上下文');

  final String label;

  const InspectorTab(this.label);
}

enum WindowSizeClass {
  /// `< 600px`: Phone single-pane with bottom tab bar and slide-over drawer.
  compact,

  /// `600px ~ 1023px`: Narrow viewport with auto-folded icon rail, 248px inline or overlay sidebar, center stage, and overlay right dock.
  medium,

  /// `>= 1024px`: Desktop / wide web layout (Divided sidebar/rail + center stage + on-demand right dock).
  expanded;

  static WindowSizeClass fromWidth(double width) {
    if (width >= 1024) return WindowSizeClass.expanded;
    if (width >= 600) return WindowSizeClass.medium;
    return WindowSizeClass.compact;
  }
}

/// Pure resolved layout geometry for a given viewport width and shell state.
class ShellViewportLayout extends Equatable {
  final WindowSizeClass sizeClass;
  final bool showSidebar;
  final bool sidebarOpen;
  final bool sidebarAsOverlay;
  final bool sidebarAutoFolded;
  final double sidebarWidth;
  final bool rightDockVisible;
  final bool rightDockAsOverlay;
  final double rightDockWidth;
  final double centerWidth;

  const ShellViewportLayout({
    required this.sizeClass,
    required this.showSidebar,
    required this.sidebarOpen,
    this.sidebarAsOverlay = false,
    required this.sidebarAutoFolded,
    required this.sidebarWidth,
    required this.rightDockVisible,
    required this.rightDockAsOverlay,
    required this.rightDockWidth,
    required this.centerWidth,
  });

  static ShellViewportLayout resolve({
    required ShellLayoutState layout,
    required double maxWidth,
    required bool showLeftList,
  }) {
    final sizeClass = WindowSizeClass.fromWidth(maxWidth);
    const railWidth = ShellLayoutState.foldedLeftSidebarWidth;
    const minCenter = ShellLayoutState.minCenterStageWidth;
    const hairline = 1.0;

    if (sizeClass == WindowSizeClass.compact) {
      return ShellViewportLayout(
        sizeClass: sizeClass,
        showSidebar: false,
        sidebarOpen: false,
        sidebarAsOverlay: false,
        sidebarAutoFolded: false,
        sidebarWidth: 0.0,
        rightDockVisible: layout.overlayInspectorOpen,
        rightDockAsOverlay: true,
        rightDockWidth: maxWidth,
        centerWidth: maxWidth,
      );
    }

    if (sizeClass == WindowSizeClass.medium) {
      const mediumSidebarWidth = ShellLayoutState.mediumLeftSidebarWidth;
      final fitsInline = maxWidth - mediumSidebarWidth - hairline >= minCenter;
      final wantsOpen = showLeftList && layout.leftSidebarManualOverrideOpen;
      final sidebarOpen = wantsOpen && fitsInline;
      final sidebarAsOverlay = wantsOpen && !fitsInline;
      final sidebarWidth = showLeftList
          ? (sidebarOpen ? mediumSidebarWidth : railWidth)
          : 0.0;
      final centerWidth = math.max(
        0.0,
        maxWidth - (showLeftList ? sidebarWidth + hairline : 0.0),
      );
      return ShellViewportLayout(
        sizeClass: sizeClass,
        showSidebar: showLeftList,
        sidebarOpen: sidebarOpen,
        sidebarAsOverlay: sidebarAsOverlay,
        sidebarAutoFolded:
            showLeftList &&
            layout.leftSidebarOpen &&
            !sidebarOpen &&
            !sidebarAsOverlay,
        sidebarWidth: sidebarWidth,
        rightDockVisible: layout.overlayInspectorOpen,
        rightDockAsOverlay: true,
        rightDockWidth: ShellLayoutState.defaultRightInspectorWidth,
        centerWidth: centerWidth,
      );
    }

    // Expanded (>= 1024px)
    final openLeft = layout.leftSidebarWidth
        .clamp(
          ShellLayoutState.minLeftSidebarWidth,
          ShellLayoutState.maxLeftSidebarWidth,
        )
        .toDouble();

    if (!layout.rightInspectorOpen) {
      final sidebarOpen = showLeftList && layout.leftSidebarOpen;
      final sidebarWidth = showLeftList
          ? (sidebarOpen ? openLeft : railWidth)
          : 0.0;
      final centerWidth = math.max(
        0.0,
        maxWidth - (showLeftList ? sidebarWidth + hairline : 0.0),
      );
      return ShellViewportLayout(
        sizeClass: sizeClass,
        showSidebar: showLeftList,
        sidebarOpen: sidebarOpen,
        sidebarAutoFolded: false,
        sidebarWidth: sidebarWidth,
        rightDockVisible: false,
        rightDockAsOverlay: false,
        rightDockWidth: 0.0,
        centerWidth: centerWidth,
      );
    }

    final desiredRight =
        (layout.rightInspectorWide
                ? maxWidth * 0.5
                : layout.rightInspectorWidth)
            .clamp(
              ShellLayoutState.minRightInspectorWidth,
              ShellLayoutState.maxRightInspectorWidth,
            )
            .toDouble();

    if (showLeftList && layout.leftSidebarOpen) {
      final threeColNeed =
          openLeft + hairline + minCenter + hairline + desiredRight;
      if (maxWidth >= threeColNeed) {
        return ShellViewportLayout(
          sizeClass: sizeClass,
          showSidebar: true,
          sidebarOpen: true,
          sidebarAutoFolded: false,
          sidebarWidth: openLeft,
          rightDockVisible: true,
          rightDockAsOverlay: false,
          rightDockWidth: desiredRight,
          centerWidth: maxWidth - openLeft - hairline - desiredRight - hairline,
        );
      }
      if (!layout.leftSidebarManualOverrideOpen) {
        final foldedNeed =
            railWidth + hairline + minCenter + hairline + desiredRight;
        if (maxWidth >= foldedNeed) {
          return ShellViewportLayout(
            sizeClass: sizeClass,
            showSidebar: true,
            sidebarOpen: false,
            sidebarAutoFolded: true,
            sidebarWidth: railWidth,
            rightDockVisible: true,
            rightDockAsOverlay: false,
            rightDockWidth: desiredRight,
            centerWidth:
                maxWidth - railWidth - hairline - desiredRight - hairline,
          );
        }
        return ShellViewportLayout(
          sizeClass: sizeClass,
          showSidebar: true,
          sidebarOpen: false,
          sidebarAutoFolded: true,
          sidebarWidth: railWidth,
          rightDockVisible: true,
          rightDockAsOverlay: true,
          rightDockWidth: math.min(
            desiredRight,
            math.max(0.0, maxWidth - railWidth - hairline),
          ),
          centerWidth: math.max(0.0, maxWidth - railWidth - hairline),
        );
      }
      // User explicitly expanded the auto-folded sidebar: overlay the dock so center stays >= 400px.
      return ShellViewportLayout(
        sizeClass: sizeClass,
        showSidebar: true,
        sidebarOpen: true,
        sidebarAutoFolded: false,
        sidebarWidth: openLeft,
        rightDockVisible: true,
        rightDockAsOverlay: true,
        rightDockWidth: math.min(
          desiredRight,
          math.max(0.0, maxWidth - openLeft - hairline),
        ),
        centerWidth: math.max(0.0, maxWidth - openLeft - hairline),
      );
    }

    // Sidebar is hidden (Settings) or user-folded: keep it folded.
    final leftReserve = showLeftList ? railWidth + hairline : 0.0;
    final foldedNeed = leftReserve + minCenter + hairline + desiredRight;
    if (maxWidth >= foldedNeed) {
      return ShellViewportLayout(
        sizeClass: sizeClass,
        showSidebar: showLeftList,
        sidebarOpen: false,
        sidebarAutoFolded: false,
        sidebarWidth: showLeftList ? railWidth : 0.0,
        rightDockVisible: true,
        rightDockAsOverlay: false,
        rightDockWidth: desiredRight,
        centerWidth: maxWidth - leftReserve - desiredRight - hairline,
      );
    }
    return ShellViewportLayout(
      sizeClass: sizeClass,
      showSidebar: showLeftList,
      sidebarOpen: false,
      sidebarAutoFolded: false,
      sidebarWidth: showLeftList ? railWidth : 0.0,
      rightDockVisible: true,
      rightDockAsOverlay: true,
      rightDockWidth: math.min(
        desiredRight,
        math.max(0.0, maxWidth - leftReserve),
      ),
      centerWidth: math.max(0.0, maxWidth - leftReserve),
    );
  }

  @override
  List<Object?> get props => [
    sizeClass,
    showSidebar,
    sidebarOpen,
    sidebarAsOverlay,
    sidebarAutoFolded,
    sidebarWidth,
    rightDockVisible,
    rightDockAsOverlay,
    rightDockWidth,
    centerWidth,
  ];
}

/// One-shot navigation intent requesting Main Session to scroll to and
/// highlight a specific conversation message target (e.g. `conv:123`).
class MainSessionMessageJumpRequest extends Equatable {
  final String targetId;
  final int token;

  const MainSessionMessageJumpRequest({
    required this.targetId,
    required this.token,
  });

  @override
  List<Object?> get props => [targetId, token];
}

class ShellLayoutState extends Equatable {
  final NavSection section;
  final NavSection lastSettingsSection;
  final bool leftSidebarOpen;
  final bool rightInspectorOpen;
  final bool overlayInspectorOpen;
  final InspectorTab inspectorTab;
  final bool mobileDrawerOpen;
  final bool leftSidebarManualOverrideOpen;
  final String? activeUserId;
  final bool snoozedTicketsExpanded;

  /// User-selected theme override (`true` dark, `false` light, `null` follow system).
  final bool? darkModeOverride;
  final double leftSidebarWidth;
  final double rightInspectorWidth;
  final bool conversationMinimapEnabled;
  final String boardViewMode; // 'kanban' | 'list'
  final bool boardShowTokens;
  final bool rightInspectorWide;
  final String? monoFontFamily;
  final double monoFontSize;
  final bool mainSessionNeedsAttentionOnly;
  final bool mainSessionQuietMode;
  final bool osNotificationsEnabled;
  final bool dockBadgeEnabled;
  final MainSessionMessageJumpRequest? pendingMainSessionJump;
  final bool externalIssuesDrawerOpen;

  static const double defaultLeftSidebarWidth = 240.0;
  static const double mediumLeftSidebarWidth = 248.0;
  static const double foldedLeftSidebarWidth = 68.0;
  static const double minLeftSidebarWidth = 220.0;
  static const double maxLeftSidebarWidth = 360.0;
  static const double defaultRightInspectorWidth = 320.0;
  static const double minRightInspectorWidth = 288.0;
  static const double maxRightInspectorWidth = 960.0;
  static const double minCenterStageWidth = 400.0;

  const ShellLayoutState({
    this.section = NavSection.workbench,
    this.lastSettingsSection = NavSection.projects,
    this.leftSidebarOpen = true,
    this.rightInspectorOpen = false,
    this.overlayInspectorOpen = false,
    this.inspectorTab = InspectorTab.tasks,
    this.mobileDrawerOpen = false,
    this.leftSidebarManualOverrideOpen = false,
    this.activeUserId,
    this.snoozedTicketsExpanded = false,
    this.darkModeOverride,
    this.leftSidebarWidth = defaultLeftSidebarWidth,
    this.rightInspectorWidth = defaultRightInspectorWidth,
    this.conversationMinimapEnabled = false,
    this.boardViewMode = 'kanban',
    this.boardShowTokens = false,
    this.rightInspectorWide = false,
    this.monoFontFamily,
    this.monoFontSize = defaultMonoFontSize,
    this.mainSessionNeedsAttentionOnly = false,
    this.mainSessionQuietMode = true,
    this.osNotificationsEnabled = true,
    this.dockBadgeEnabled = true,
    this.pendingMainSessionJump,
    this.externalIssuesDrawerOpen = false,
  });

  bool get darkMode => darkModeOverride ?? false;

  bool isDarkFor(Brightness platformBrightness) =>
      darkModeOverride ?? (platformBrightness == Brightness.dark);

  bool isInspectorVisible(WindowSizeClass sizeClass) =>
      sizeClass == WindowSizeClass.expanded
      ? rightInspectorOpen
      : overlayInspectorOpen;

  ShellLayoutState copyWith({
    NavSection? section,
    NavSection? lastSettingsSection,
    bool? leftSidebarOpen,
    bool? rightInspectorOpen,
    bool? overlayInspectorOpen,
    InspectorTab? inspectorTab,
    bool? mobileDrawerOpen,
    bool? leftSidebarManualOverrideOpen,
    String? activeUserId,
    bool clearActiveUserId = false,
    bool? snoozedTicketsExpanded,
    bool? darkModeOverride,
    bool clearDarkModeOverride = false,
    double? leftSidebarWidth,
    double? rightInspectorWidth,
    bool? conversationMinimapEnabled,
    String? boardViewMode,
    bool? boardShowTokens,
    bool? rightInspectorWide,
    String? monoFontFamily,
    bool clearMonoFontFamily = false,
    double? monoFontSize,
    bool? mainSessionNeedsAttentionOnly,
    bool? mainSessionQuietMode,
    bool? osNotificationsEnabled,
    bool? dockBadgeEnabled,
    MainSessionMessageJumpRequest? pendingMainSessionJump,
    bool clearPendingMainSessionJump = false,
    bool? externalIssuesDrawerOpen,
  }) {
    return ShellLayoutState(
      section: section ?? this.section,
      lastSettingsSection: lastSettingsSection ?? this.lastSettingsSection,
      leftSidebarOpen: leftSidebarOpen ?? this.leftSidebarOpen,
      rightInspectorOpen: rightInspectorOpen ?? this.rightInspectorOpen,
      overlayInspectorOpen: overlayInspectorOpen ?? this.overlayInspectorOpen,
      inspectorTab: inspectorTab ?? this.inspectorTab,
      mobileDrawerOpen: mobileDrawerOpen ?? this.mobileDrawerOpen,
      leftSidebarManualOverrideOpen:
          leftSidebarManualOverrideOpen ?? this.leftSidebarManualOverrideOpen,
      activeUserId: clearActiveUserId
          ? null
          : (activeUserId ?? this.activeUserId),
      snoozedTicketsExpanded:
          snoozedTicketsExpanded ?? this.snoozedTicketsExpanded,
      darkModeOverride: clearDarkModeOverride
          ? null
          : (darkModeOverride ?? this.darkModeOverride),
      leftSidebarWidth: leftSidebarWidth ?? this.leftSidebarWidth,
      rightInspectorWidth: rightInspectorWidth ?? this.rightInspectorWidth,
      conversationMinimapEnabled:
          conversationMinimapEnabled ?? this.conversationMinimapEnabled,
      boardViewMode: boardViewMode ?? this.boardViewMode,
      boardShowTokens: boardShowTokens ?? this.boardShowTokens,
      rightInspectorWide: rightInspectorWide ?? this.rightInspectorWide,
      monoFontFamily: clearMonoFontFamily
          ? null
          : (monoFontFamily ?? this.monoFontFamily),
      monoFontSize: (monoFontSize ?? this.monoFontSize).clamp(
        minMonoFontSize,
        maxMonoFontSize,
      ),
      mainSessionNeedsAttentionOnly:
          mainSessionNeedsAttentionOnly ?? this.mainSessionNeedsAttentionOnly,
      mainSessionQuietMode: mainSessionQuietMode ?? this.mainSessionQuietMode,
      osNotificationsEnabled:
          osNotificationsEnabled ?? this.osNotificationsEnabled,
      dockBadgeEnabled: dockBadgeEnabled ?? this.dockBadgeEnabled,
      pendingMainSessionJump: clearPendingMainSessionJump
          ? null
          : (pendingMainSessionJump ?? this.pendingMainSessionJump),
      externalIssuesDrawerOpen:
          externalIssuesDrawerOpen ?? this.externalIssuesDrawerOpen,
    );
  }

  @override
  List<Object?> get props => [
    section,
    lastSettingsSection,
    leftSidebarOpen,
    rightInspectorOpen,
    overlayInspectorOpen,
    inspectorTab,
    mobileDrawerOpen,
    leftSidebarManualOverrideOpen,
    activeUserId,
    snoozedTicketsExpanded,
    darkModeOverride,
    leftSidebarWidth,
    rightInspectorWidth,
    conversationMinimapEnabled,
    boardViewMode,
    boardShowTokens,
    rightInspectorWide,
    monoFontFamily,
    monoFontSize,
    mainSessionNeedsAttentionOnly,
    mainSessionQuietMode,
    osNotificationsEnabled,
    dockBadgeEnabled,
    pendingMainSessionJump,
    externalIssuesDrawerOpen,
  ];
}

class ShellLayoutCubit extends Cubit<ShellLayoutState> {
  final UiPreferencesStorage? _storage;
  int _nextMessageJumpToken = 0;

  ShellLayoutCubit({UiPreferencesStorage? storage})
    : _storage = storage,
      super(_initialStateFrom(storage));

  static ShellLayoutState _initialStateFrom(UiPreferencesStorage? storage) {
    if (storage == null) return const ShellLayoutState();
    final lastUserId = storage.loadLastUserId();
    final savedSidebar = lastUserId != null
        ? (storage.loadLeftSidebarOpen(userId: lastUserId) ??
              storage.loadLeftSidebarOpen())
        : storage.loadLeftSidebarOpen();
    final savedRightOpen = storage.loadRightInspectorOpen();
    final savedTheme = storage.loadThemePreference();
    final savedLeftWidth = storage.loadLeftSidebarWidth();
    final savedRightWidth = storage.loadRightInspectorWidth();
    final savedMinimap = storage.loadConversationMinimapEnabled();
    final savedBoardView = storage.loadBoardViewMode();
    final savedBoardTokens = storage.loadBoardShowTokens();
    final savedMonoFamily = storage.loadMonoFontFamily();
    final savedMonoSize = storage.loadMonoFontSize();
    final savedQuietMode = storage.loadMainSessionQuietMode();
    final savedOsNotifications = storage.loadOsNotificationsEnabled();
    final savedDockBadge = storage.loadDockBadgeEnabled();
    final bool? override = switch (savedTheme) {
      'dark' => true,
      'light' => false,
      _ => null,
    };
    final boardView = savedBoardView == 'list' ? 'list' : 'kanban';
    return ShellLayoutState(
      leftSidebarOpen: savedSidebar ?? true,
      rightInspectorOpen: savedRightOpen ?? false,
      activeUserId: lastUserId,
      darkModeOverride: override,
      leftSidebarWidth:
          (savedLeftWidth ?? ShellLayoutState.defaultLeftSidebarWidth).clamp(
            ShellLayoutState.minLeftSidebarWidth,
            ShellLayoutState.maxLeftSidebarWidth,
          ),
      rightInspectorWidth:
          (savedRightWidth ?? ShellLayoutState.defaultRightInspectorWidth)
              .clamp(
                ShellLayoutState.minRightInspectorWidth,
                ShellLayoutState.maxRightInspectorWidth,
              ),
      conversationMinimapEnabled: savedMinimap ?? false,
      boardViewMode: boardView,
      boardShowTokens: savedBoardTokens ?? false,
      monoFontFamily: savedMonoFamily,
      monoFontSize: (savedMonoSize ?? defaultMonoFontSize).clamp(
        minMonoFontSize,
        maxMonoFontSize,
      ),
      mainSessionQuietMode: savedQuietMode ?? true,
      osNotificationsEnabled: savedOsNotifications ?? true,
      dockBadgeEnabled: savedDockBadge ?? true,
    );
  }

  void selectSection(NavSection section) {
    emit(
      state.copyWith(
        section: section,
        lastSettingsSection: section.isSettings
            ? section
            : state.lastSettingsSection,
        mobileDrawerOpen: false,
        leftSidebarManualOverrideOpen: false,
        overlayInspectorOpen: false,
        clearPendingMainSessionJump: section != NavSection.workbench,
      ),
    );
  }

  /// Navigates to Main Session (`NavSection.workbench`) and schedules a
  /// one-shot jump to [targetId] (e.g. `conv:42`) once the view mounts.
  void openMainSessionMessage(String targetId) {
    final normalized = targetId.trim();
    if (normalized.isEmpty) return;
    final token = ++_nextMessageJumpToken;
    emit(
      state.copyWith(
        section: NavSection.workbench,
        mobileDrawerOpen: false,
        leftSidebarManualOverrideOpen: false,
        overlayInspectorOpen: false,
        pendingMainSessionJump: MainSessionMessageJumpRequest(
          targetId: normalized,
          token: token,
        ),
      ),
    );
  }

  /// Clears the pending Main Session jump intent once consumed or canceled.
  /// When [token] is provided, only clears if the active request matches.
  void clearPendingMainSessionJump({int? token}) {
    final pending = state.pendingMainSessionJump;
    if (pending == null) return;
    if (token != null && pending.token != token) return;
    emit(state.copyWith(clearPendingMainSessionJump: true));
  }

  /// Navigates to the Tasks stage (`NavSection.work`, `kanban` | `list`).
  /// Legacy modes (`plans` | `deps` -> `NavSection.plans`, `artifacts` ->
  /// `NavSection.artifacts`) automatically route to their top-level sections.
  void openWork({String? mode}) {
    if (mode == 'plans' || mode == 'deps') {
      openPlans();
      return;
    }
    if (mode == 'artifacts') {
      selectSection(NavSection.artifacts);
      return;
    }
    final normalizedMode = switch (mode) {
      'kanban' || 'list' => mode,
      _ => null,
    };
    final effectiveExisting =
        (state.boardViewMode == 'list' || state.boardViewMode == 'kanban')
        ? state.boardViewMode
        : 'kanban';
    emit(
      state.copyWith(
        section: NavSection.work,
        boardViewMode: normalizedMode ?? effectiveExisting,
        mobileDrawerOpen: false,
        leftSidebarManualOverrideOpen: false,
        overlayInspectorOpen: false,
        clearPendingMainSessionJump: true,
      ),
    );
    if (normalizedMode != null) {
      final storage = _storage;
      if (storage != null) {
        unawaited(storage.saveBoardViewMode(normalizedMode));
      }
    }
  }

  /// Navigates to the Plans stage (`NavSection.plans`).
  void openPlans() {
    emit(
      state.copyWith(
        section: NavSection.plans,
        mobileDrawerOpen: false,
        leftSidebarManualOverrideOpen: false,
        overlayInspectorOpen: false,
        clearPendingMainSessionJump: true,
      ),
    );
  }

  void setMainSessionNeedsAttentionOnly(bool value) {
    if (state.mainSessionNeedsAttentionOnly == value) return;
    emit(state.copyWith(mainSessionNeedsAttentionOnly: value));
  }

  void setMainSessionQuietMode(bool value) {
    if (state.mainSessionQuietMode == value) return;
    emit(state.copyWith(mainSessionQuietMode: value));
    final storage = _storage;
    if (storage != null) {
      unawaited(storage.saveMainSessionQuietMode(value));
    }
  }

  void toggleMainSessionQuietMode() =>
      setMainSessionQuietMode(!state.mainSessionQuietMode);

  void openSettings([NavSection? tab]) {
    selectSection(tab ?? state.lastSettingsSection);
  }

  void toggleSettings() {
    if (state.section.isSettings) {
      selectSection(NavSection.workbench);
    } else {
      openSettings();
    }
  }

  void toggleLeftSidebar({bool? currentlyVisuallyOpen}) {
    final isOpenNow = currentlyVisuallyOpen ?? state.leftSidebarOpen;
    if (isOpenNow) {
      emit(
        state.copyWith(
          leftSidebarOpen: false,
          leftSidebarManualOverrideOpen: false,
        ),
      );
      final storage = _storage;
      if (storage != null) {
        unawaited(
          storage.saveLeftSidebarOpen(false, userId: state.activeUserId),
        );
      }
      return;
    }
    if (!state.leftSidebarOpen) {
      emit(
        state.copyWith(
          leftSidebarOpen: true,
          leftSidebarManualOverrideOpen: true,
          overlayInspectorOpen: false,
        ),
      );
      final storage = _storage;
      if (storage != null) {
        unawaited(
          storage.saveLeftSidebarOpen(true, userId: state.activeUserId),
        );
      }
      return;
    }
    // Currently product auto-folded while user preference is open: let user override temporarily.
    emit(
      state.copyWith(
        leftSidebarManualOverrideOpen: true,
        overlayInspectorOpen: false,
      ),
    );
  }

  void openMobileDrawer() {
    if (state.mobileDrawerOpen) return;
    emit(state.copyWith(mobileDrawerOpen: true, overlayInspectorOpen: false));
  }

  void closeMobileDrawer() {
    if (!state.mobileDrawerOpen) return;
    emit(state.copyWith(mobileDrawerOpen: false));
  }

  void toggleMobileDrawer() {
    if (state.mobileDrawerOpen) {
      closeMobileDrawer();
    } else {
      openMobileDrawer();
    }
  }

  void openExternalIssuesDrawer() {
    emit(
      state.copyWith(section: NavSection.work, externalIssuesDrawerOpen: true),
    );
  }

  void closeExternalIssuesDrawer() {
    if (!state.externalIssuesDrawerOpen) return;
    emit(state.copyWith(externalIssuesDrawerOpen: false));
  }

  void toggleExternalIssuesDrawer() {
    if (state.externalIssuesDrawerOpen) {
      closeExternalIssuesDrawer();
    } else {
      openExternalIssuesDrawer();
    }
  }

  void clearSidebarAutoFoldOverride() {
    if (!state.leftSidebarManualOverrideOpen) return;
    emit(state.copyWith(leftSidebarManualOverrideOpen: false));
  }

  void setActiveUser(String? userId) {
    final trimmed = userId?.trim();
    final normalized = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    if (normalized == state.activeUserId) return;
    final switchingUser =
        state.activeUserId != null && normalized != state.activeUserId;
    final storage = _storage;
    bool nextSidebarOpen = state.leftSidebarOpen;
    if (storage != null) {
      unawaited(storage.saveLastUserId(normalized));
      if (normalized != null) {
        final saved = storage.loadLeftSidebarOpen(userId: normalized);
        if (saved != null) {
          nextSidebarOpen = saved;
        } else if (switchingUser) {
          nextSidebarOpen = true;
        }
      }
    } else if (switchingUser) {
      nextSidebarOpen = true;
    }
    emit(
      state.copyWith(
        activeUserId: normalized,
        clearActiveUserId: normalized == null,
        leftSidebarOpen: nextSidebarOpen,
        leftSidebarManualOverrideOpen: false,
      ),
    );
  }

  void toggleRightInspector({
    WindowSizeClass sizeClass = WindowSizeClass.expanded,
  }) {
    if (sizeClass == WindowSizeClass.expanded) {
      final next = !state.rightInspectorOpen;
      emit(
        state.copyWith(
          rightInspectorOpen: next,
          leftSidebarManualOverrideOpen: false,
        ),
      );
      final storage = _storage;
      if (storage != null) {
        unawaited(storage.saveRightInspectorOpen(next));
      }
    } else {
      emit(
        state.copyWith(
          overlayInspectorOpen: !state.overlayInspectorOpen,
          mobileDrawerOpen: false,
          leftSidebarManualOverrideOpen: false,
        ),
      );
    }
  }

  void openInspector({
    WindowSizeClass sizeClass = WindowSizeClass.expanded,
    InspectorTab? tab,
  }) {
    emit(
      state.copyWith(
        inspectorTab: tab ?? state.inspectorTab,
        rightInspectorOpen: sizeClass == WindowSizeClass.expanded
            ? true
            : state.rightInspectorOpen,
        overlayInspectorOpen: sizeClass != WindowSizeClass.expanded
            ? true
            : state.overlayInspectorOpen,
        mobileDrawerOpen: false,
        leftSidebarManualOverrideOpen: false,
      ),
    );
    if (sizeClass == WindowSizeClass.expanded) {
      final storage = _storage;
      if (storage != null) {
        unawaited(storage.saveRightInspectorOpen(true));
      }
    }
  }

  void closeOverlayInspector() {
    emit(
      state.copyWith(
        overlayInspectorOpen: false,
        leftSidebarManualOverrideOpen: false,
      ),
    );
  }

  void selectInspectorTab(InspectorTab tab) {
    emit(state.copyWith(inspectorTab: tab));
  }

  void toggleSnoozedTickets() {
    emit(state.copyWith(snoozedTicketsExpanded: !state.snoozedTicketsExpanded));
  }

  void setThemeOverride(bool? darkModeOverride) {
    emit(
      state.copyWith(
        darkModeOverride: darkModeOverride,
        clearDarkModeOverride: darkModeOverride == null,
      ),
    );
    final storage = _storage;
    if (storage != null) {
      final mode = switch (darkModeOverride) {
        true => 'dark',
        false => 'light',
        null => 'system',
      };
      unawaited(storage.saveThemePreference(mode));
    }
  }

  void setLeftSidebarWidth(double width, {bool persist = true}) {
    final clamped = width.clamp(
      ShellLayoutState.minLeftSidebarWidth,
      ShellLayoutState.maxLeftSidebarWidth,
    );
    if ((clamped - state.leftSidebarWidth).abs() < 0.5) return;
    emit(state.copyWith(leftSidebarWidth: clamped));
    if (persist) {
      persistLeftSidebarWidth();
    }
  }

  void persistLeftSidebarWidth() {
    final storage = _storage;
    if (storage != null) {
      unawaited(storage.saveLeftSidebarWidth(state.leftSidebarWidth));
    }
  }

  void setRightInspectorWidth(double width, {bool persist = true}) {
    final clamped = width.clamp(
      ShellLayoutState.minRightInspectorWidth,
      ShellLayoutState.maxRightInspectorWidth,
    );
    if (!state.rightInspectorWide &&
        (clamped - state.rightInspectorWidth).abs() < 0.5) {
      return;
    }
    emit(
      state.copyWith(rightInspectorWidth: clamped, rightInspectorWide: false),
    );
    if (persist) {
      persistRightInspectorWidth();
    }
  }

  void persistRightInspectorWidth() {
    final storage = _storage;
    if (storage != null) {
      unawaited(storage.saveRightInspectorWidth(state.rightInspectorWidth));
    }
  }

  void toggleRightInspectorWide() {
    setRightInspectorWide(!state.rightInspectorWide);
  }

  void setRightInspectorWide(bool wide) {
    if (wide == state.rightInspectorWide) return;
    emit(state.copyWith(rightInspectorWide: wide));
  }

  void setMonoFontFamily(String? family) {
    final trimmed = family?.trim();
    final normalized = trimmed == null || trimmed.isEmpty ? null : trimmed;
    if (normalized == state.monoFontFamily) return;
    emit(
      state.copyWith(
        monoFontFamily: normalized,
        clearMonoFontFamily: normalized == null,
      ),
    );
    final storage = _storage;
    if (storage != null) {
      unawaited(storage.saveMonoFontFamily(normalized));
    }
  }

  void setMonoFontSize(double size) {
    final clamped = size.clamp(minMonoFontSize, maxMonoFontSize);
    if ((clamped - state.monoFontSize).abs() < 0.01) return;
    emit(state.copyWith(monoFontSize: clamped));
    final storage = _storage;
    if (storage != null) {
      unawaited(storage.saveMonoFontSize(clamped));
    }
  }

  void resetMonoFont() {
    emit(
      state.copyWith(
        clearMonoFontFamily: true,
        monoFontSize: defaultMonoFontSize,
      ),
    );
    final storage = _storage;
    if (storage != null) {
      unawaited(storage.saveMonoFontFamily(null));
      unawaited(storage.saveMonoFontSize(defaultMonoFontSize));
    }
  }

  void setConversationMinimapEnabled(bool enabled) {
    if (enabled == state.conversationMinimapEnabled) return;
    emit(state.copyWith(conversationMinimapEnabled: enabled));
    final storage = _storage;
    if (storage != null) {
      unawaited(storage.saveConversationMinimapEnabled(enabled));
    }
  }

  void setBoardViewMode(String mode) {
    if (mode == 'plans' || mode == 'deps') {
      openPlans();
      return;
    }
    if (mode == 'artifacts') {
      selectSection(NavSection.artifacts);
      return;
    }
    final normalized = mode == 'list' ? 'list' : 'kanban';
    if (normalized == state.boardViewMode) return;
    emit(state.copyWith(boardViewMode: normalized));
    final storage = _storage;
    if (storage != null) {
      unawaited(storage.saveBoardViewMode(normalized));
    }
  }

  void setBoardShowTokens(bool show) {
    if (show == state.boardShowTokens) return;
    emit(state.copyWith(boardShowTokens: show));
    final storage = _storage;
    if (storage != null) {
      unawaited(storage.saveBoardShowTokens(show));
    }
  }

  void setOsNotificationsEnabled(bool enabled) {
    if (enabled == state.osNotificationsEnabled) return;
    emit(state.copyWith(osNotificationsEnabled: enabled));
    final storage = _storage;
    if (storage != null) {
      unawaited(storage.saveOsNotificationsEnabled(enabled));
    }
  }

  void setDockBadgeEnabled(bool enabled) {
    if (enabled == state.dockBadgeEnabled) return;
    emit(state.copyWith(dockBadgeEnabled: enabled));
    final storage = _storage;
    if (storage != null) {
      unawaited(storage.saveDockBadgeEnabled(enabled));
    }
  }

  void toggleThemeMode({Brightness? platformBrightness}) {
    final currentlyDark = platformBrightness != null
        ? state.isDarkFor(platformBrightness)
        : state.darkMode;
    setThemeOverride(!currentlyDark);
  }
}
