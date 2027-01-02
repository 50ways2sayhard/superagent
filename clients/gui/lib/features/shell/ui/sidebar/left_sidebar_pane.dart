import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart' show HardwareKeyboard, KeyEvent;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/macos_window_chrome.dart';
import '../../../../core/platform/shortcut_platform.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/accessible_popover.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/formatting.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/persistent_scroll_controller.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../governance/ui/shared/governance_unsaved_guard.dart';
import '../../../insights/state/insights_bloc.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../state/attention_summary.dart';
import '../../state/shell_layout_cubit.dart';
import 'divided_sidebar_slot.dart';

const double _kEdgeGap = 16.0;
const double _kControlRadius = 12.0; // 28 outer - 16 gap = 12
const double _kInnerClearRadius = 8.0; // 12 - 4
const double _kDesktopRowHeight = 36.0;
const double _kCompactRowHeight = 44.0;
const double _kIconSize = 18.0;
const double _kIconInnerPad = 9.0; // 16 + 9 + 9 = 34px = 68px rail / 2
const double _kGroupHeaderHeight = 32.0;

String _foldShortcutLabel(BuildContext context) =>
    isMacOsShortcutPlatform(context) ? '⌘\\' : 'Ctrl+\\';

/// Left global navigation & workspace project switcher sidebar (Divided style):
/// - Same background (`tokens.canvas`) as the main page, single trailing hairline
/// - Exact 240px open / 68px icon rail geometry with 36px rows and 18px icons
///   centered at 34px from the window's start edge
/// - Single persistent fold button sliding on the top row
/// - All navigation items scroll between the pinned top header and bottom account
class LeftSidebarPane extends StatefulWidget {
  final VoidCallback? onSelectItem;
  final WindowSizeClass sizeClass;
  final DividedSidebarMetrics? metrics;
  final FocusNode? foldButtonFocusNode;
  final VoidCallback? onToggleFold;

  const LeftSidebarPane({
    super.key,
    this.onSelectItem,
    this.sizeClass = WindowSizeClass.expanded,
    this.metrics,
    this.foldButtonFocusNode,
    this.onToggleFold,
  });

  @override
  State<LeftSidebarPane> createState() => _LeftSidebarPaneState();
}

class _LeftSidebarPaneState extends State<LeftSidebarPane> {
  final PersistentScrollController _scrollController =
      PersistentScrollController(
        storageId: 'shell.scroll.sidebar',
        debugLabel: 'shell.scroll.sidebar',
      );
  bool _plansExpanded = true;
  final ValueNotifier<bool> _shortcutHintsVisible = ValueNotifier<bool>(false);
  late final AppLifecycleListener _lifecycleListener;

  bool _useMacShortcuts = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    _lifecycleListener = AppLifecycleListener(
      onInactive: _hideShortcutHints,
      onHide: _hideShortcutHints,
      onPause: _hideShortcutHints,
      onDetach: _hideShortcutHints,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _useMacShortcuts = isMacOsShortcutPlatform(context);
    _shortcutHintsVisible.value = _isPrimaryShortcutModifierPressed(
      useMacShortcuts: _useMacShortcuts,
    );
  }

  bool _handleHardwareKey(KeyEvent event) {
    if (!mounted) return false;
    final pressed = _isPrimaryShortcutModifierPressed(
      useMacShortcuts: _useMacShortcuts,
    );
    if (_shortcutHintsVisible.value != pressed) {
      _shortcutHintsVisible.value = pressed;
    }
    return false;
  }

  void _hideShortcutHints() {
    if (mounted && _shortcutHintsVisible.value) {
      _shortcutHintsVisible.value = false;
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _lifecycleListener.dispose();
    _shortcutHintsVisible.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _togglePlansExpanded() {
    setState(() => _plansExpanded = !_plansExpanded);
  }

  Future<void> _navigateGuarded(
    BuildContext context, {
    required bool alreadyActive,
    required VoidCallback navigate,
    VoidCallback? onSelectItem,
  }) async {
    if (!alreadyActive) {
      final proceed = await confirmDiscardBeforeGovernanceNavigation(context);
      if (!proceed || !context.mounted) return;
    }
    navigate();
    onSelectItem?.call();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final layout = context.watch<ShellLayoutCubit>().state;
    final conn = context.watch<ConnectionBloc>().state;
    final gov = context.watch<GovernanceBloc>().state;
    final boardTickets = context.select(
      (TicketBoardCubit c) => c.state.tickets,
    );
    final selectedScope = context.select(
      (TicketBoardCubit c) => c.state.selectedProjectScope,
    );
    final plansSlice = context.select(
      (PlansBloc b) => (
        plans: b.state.plans,
        deletedPlanIds: b.state.deletedPlanIds,
        pendingHumanQuestionCounts: b.state.pendingHumanQuestionCounts,
        unreadConversationCounts: b.state.unreadConversationCounts,
        selectedPlanId: b.state.selectedPlanId,
      ),
    );
    final plans = PlansState(
      plans: plansSlice.plans,
      deletedPlanIds: plansSlice.deletedPlanIds,
      pendingHumanQuestionCounts: plansSlice.pendingHumanQuestionCounts,
      unreadConversationCounts: plansSlice.unreadConversationCounts,
      selectedPlanId: plansSlice.selectedPlanId,
    );
    final conversationItems = context.select(
      (MainSessionBloc b) => b.state.conversationItems,
    );
    final attentionSummary = computeAttentionSummary(
      tickets: boardTickets,
      plans: plans.plans,
      conversationItems: conversationItems,
      deletedPlanIds: plans.deletedPlanIds,
      pendingPlanHumanQuestionCounts: plans.pendingHumanQuestionCounts,
    );
    final needsPersonCount = attentionSummary.totalCount;
    final onSelectItem = widget.onSelectItem;

    final nonArchivedTickets = boardTickets
        .where((t) => !t.phase.isArchived)
        .toList();
    final cronActiveCount = gov.cronActiveCount;
    final healthAlertCount = conn.hubStatus?.items.length ?? 0;
    final pendingPromotionCount = context.select<InsightsBloc?, int>(
      (b) => b?.state.pendingPromotionCount ?? 0,
    );
    final hasProjectScope =
        selectedScope != null && selectedScope.trim().isNotEmpty;
    final normalizedScope = hasProjectScope ? selectedScope.trim() : null;
    final scopedNonArchivedTickets = normalizedScope == null
        ? nonArchivedTickets
        : nonArchivedTickets
              .where((t) => t.projectLabel == normalizedScope)
              .toList();
    final activePlans = plans.activePlans(projectScope: normalizedScope);
    final plansNeedsAttention = plans.needsAttentionCount(
      projectScope: normalizedScope,
    );
    final plansUnreadTotal = plans.totalUnreadCount(
      projectScope: normalizedScope,
    );

    final isCompact = widget.sizeClass == WindowSizeClass.compact;
    final metrics =
        widget.metrics ??
        DividedSidebarMetrics.open(
          expandedWidth: isCompact
              ? 320.0
              : ShellLayoutState.defaultLeftSidebarWidth,
        );
    final labelOpacity = isCompact ? 1.0 : metrics.labelOpacity;
    final railOpacity = isCompact ? 0.0 : metrics.railOpacity;
    final isFolded = !isCompact && metrics.isFolded;
    final isVisuallyOpen = isCompact || metrics.expandProgress >= 0.5;
    final rowHeight = isCompact ? _kCompactRowHeight : _kDesktopRowHeight;
    final expandedInnerWidth = (metrics.expandedWidth - _kEdgeGap * 2).clamp(
      rowHeight,
      600.0,
    );
    final topPad = isMacOsDesktopChrome && !isCompact ? 44.0 : _kEdgeGap;
    final foldShortcut = _foldShortcutLabel(context);
    final shortcutPrefix = _shortcutPrefix(context);
    final showAttentionOnFoldBtn =
        !isCompact && railOpacity > 0.01 && needsPersonCount > 0;
    final isRtl = Directionality.of(context) == TextDirection.rtl;

    void handleFoldTap() {
      final cb = widget.onToggleFold;
      if (cb != null) {
        cb();
      } else {
        context.read<ShellLayoutCubit>().toggleLeftSidebar(
          currentlyVisuallyOpen: isVisuallyOpen,
        );
      }
    }

    Widget content = Column(
      key: const Key('shell.leftSidebar'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Pinned top header: brand + single persistent fold/close button.
        MacOsWindowDragArea(
          child: Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              _kEdgeGap,
              topPad,
              _kEdgeGap,
              12.0,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: rowHeight),
              child: Stack(
                alignment: AlignmentDirectional.centerStart,
                clipBehavior: Clip.none,
                children: [
                  IgnorePointer(
                    ignoring: labelOpacity < 0.05,
                    child: Opacity(
                      opacity: labelOpacity,
                      child: ClipRect(
                        child: SizedBox(
                          width: (metrics.currentWidth - _kEdgeGap * 2).clamp(
                            0.0,
                            expandedInnerWidth,
                          ),
                          child: OverflowBox(
                            fit: OverflowBoxFit.deferToChild,
                            alignment: AlignmentDirectional.centerStart,
                            minWidth: expandedInnerWidth,
                            maxWidth: expandedInnerWidth,
                            child: Padding(
                              padding: EdgeInsetsDirectional.only(
                                end: rowHeight + 4.0,
                              ),
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: rowHeight,
                                    height: rowHeight,
                                    child: Center(
                                      child: Icon(
                                        LucideIcons.bot,
                                        size: _kIconSize,
                                        color: tokens.textPrimary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 9),
                                  Flexible(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 4,
                                      ),
                                      child: Text(
                                        '工作台',
                                        maxLines: 1,
                                        softWrap: false,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.typography.body.md
                                            .copyWith(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w600,
                                              color: tokens.textPrimary,
                                            ),
                                      ),
                                    ),
                                  ),
                                  if (needsPersonCount > 0 &&
                                      labelOpacity > 0.01) ...[
                                    const SizedBox(width: 6),
                                    // live-region-static
                                    Container(
                                      key: const Key(
                                        'shell.nav.workbenchBadge',
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: tokens.dangerSurface,
                                        borderRadius: BorderRadius.circular(
                                          AppVisualTokens.radiusFull,
                                        ),
                                      ),
                                      child: Text(
                                        needsPersonCount > 99
                                            ? '99+'
                                            : '$needsPersonCount',
                                        style: TextStyle(
                                          color: tokens.dangerText,
                                          fontSize: 10,
                                          fontWeight: FontWeight.w700,
                                          height: 1.2,
                                        ),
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
                  ),
                  PositionedDirectional(
                    end: 0,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: isCompact
                          ? AppTooltip(
                              message: '关闭导航 (Esc)',
                              child: _FocusableSidebarControl(
                                key: const Key('shell.closeMobileDrawerButton'),
                                width: rowHeight,
                                minHeight: rowHeight,
                                radius: _kControlRadius,
                                semanticLabel: '关闭导航菜单',
                                onTap: () =>
                                    (widget.onToggleFold ??
                                    () => context
                                        .read<ShellLayoutCubit>()
                                        .closeMobileDrawer())(),
                                builder: (context, hovered, focused) => Center(
                                  child: Icon(
                                    LucideIcons.x,
                                    size: _kIconSize,
                                    color: hovered
                                        ? tokens.textPrimary
                                        : tokens.textSecondary,
                                  ),
                                ),
                              ),
                            )
                          : Stack(
                              clipBehavior: Clip.none,
                              children: [
                                AppTooltip(
                                  message: isVisuallyOpen
                                      ? '收起侧栏 ($foldShortcut)'
                                      : (needsPersonCount > 0
                                            ? '展开侧栏 ($foldShortcut) · $needsPersonCount 项待你决定'
                                            : '展开侧栏 ($foldShortcut)'),
                                  tipAnchor: isFolded
                                      ? AlignmentDirectional.centerStart
                                      : Alignment.bottomCenter,
                                  childAnchor: isFolded
                                      ? AlignmentDirectional.centerEnd
                                      : Alignment.topCenter,
                                  child: _FocusableSidebarControl(
                                    key: const Key(
                                      'shell.toggleLeftSidebarButton',
                                    ),
                                    focusNode: widget.foldButtonFocusNode,
                                    width: _kDesktopRowHeight,
                                    minHeight: _kDesktopRowHeight,
                                    radius: _kControlRadius,
                                    semanticLabel: isVisuallyOpen
                                        ? '收起侧栏'
                                        : (needsPersonCount > 0
                                              ? '展开侧栏，$needsPersonCount 项待你决定'
                                              : '展开侧栏'),
                                    expanded: isVisuallyOpen,
                                    onTap: handleFoldTap,
                                    builder: (context, hovered, focused) =>
                                        Center(
                                          child: Icon(
                                            isVisuallyOpen
                                                ? LucideIcons.panelLeftClose
                                                : LucideIcons.panelLeftOpen,
                                            size: _kIconSize,
                                            color: hovered
                                                ? tokens.textPrimary
                                                : tokens.textSecondary,
                                          ),
                                        ),
                                  ),
                                ),
                                if (showAttentionOnFoldBtn)
                                  PositionedDirectional(
                                    end: -3,
                                    top: -3,
                                    child: IgnorePointer(
                                      child: Opacity(
                                        opacity: railOpacity,
                                        child: Container(
                                          key: const Key(
                                            'shell.header.sidebarHiddenAttentionBadge',
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 4,
                                            vertical: 1,
                                          ),
                                          decoration: BoxDecoration(
                                            color: tokens.dangerBadgeBg,
                                            borderRadius: BorderRadius.circular(
                                              AppVisualTokens.radiusFull,
                                            ),
                                          ),
                                          constraints: const BoxConstraints(
                                            minWidth: 15,
                                          ),
                                          child: Text(
                                            needsPersonCount > 99
                                                ? '99+'
                                                : '$needsPersonCount',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w700,
                                              color: tokens.dangerBadgeFg,
                                              height: 1.15,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        // Scrollable navigation body (all nav items scroll together between pinned header and footer).
        Expanded(
          child: ListView(
            key: const Key('shell.sidebar.navList'),
            controller: _scrollController,
            padding: const EdgeInsetsDirectional.fromSTEB(
              _kEdgeGap,
              0,
              _kEdgeGap,
              8.0,
            ),
            children: [
              _SidebarNavEntryTile(
                tileKey: const Key('shell.routerEntryTile'),
                icon: LucideIcons.sparkles,
                label: '主会话',
                shortcutHint: isCompact ? null : '${shortcutPrefix}1',
                revealShortcutHintsListenable: _shortcutHintsVisible,
                selected: layout.section == NavSection.workbench,
                rowHeight: rowHeight,
                expandedInnerWidth: expandedInnerWidth,
                labelOpacity: labelOpacity,
                railOpacity: railOpacity,
                isFolded: isFolded,
                onTap: () => _navigateGuarded(
                  context,
                  alreadyActive: layout.section == NavSection.workbench,
                  navigate: () => context
                      .read<ShellLayoutCubit>()
                      .selectSection(NavSection.workbench),
                  onSelectItem: onSelectItem,
                ),
              ),
              const SizedBox(height: 2),
              _SidebarNavEntryTile(
                tileKey: const Key('shell.nav.work'),
                icon: LucideIcons.kanban,
                label: '任务',
                count: scopedNonArchivedTickets.length,
                shortcutHint: isCompact ? null : '${shortcutPrefix}2',
                revealShortcutHintsListenable: _shortcutHintsVisible,
                selected: layout.section == NavSection.work,
                rowHeight: rowHeight,
                expandedInnerWidth: expandedInnerWidth,
                labelOpacity: labelOpacity,
                railOpacity: railOpacity,
                isFolded: isFolded,
                onTap: () => _navigateGuarded(
                  context,
                  alreadyActive: layout.section == NavSection.work,
                  navigate: () => context.read<ShellLayoutCubit>().openWork(),
                  onSelectItem: onSelectItem,
                ),
              ),
              const SizedBox(height: 2),
              _buildPlansEntry(
                context,
                layout: layout,
                plans: plans,
                activePlans: activePlans,
                plansNeedsAttention: plansNeedsAttention,
                plansUnreadTotal: plansUnreadTotal,
                shortcutHint: isCompact ? null : '${shortcutPrefix}3',
                revealShortcutHintsListenable: _shortcutHintsVisible,
                rowHeight: rowHeight,
                expandedInnerWidth: expandedInnerWidth,
                labelOpacity: labelOpacity,
                railOpacity: railOpacity,
                expandProgress: isCompact ? 1.0 : metrics.expandProgress,
                isFolded: isFolded,
                onSelectItem: onSelectItem,
              ),
              const SizedBox(height: 2),
              _SidebarNavEntryTile(
                tileKey: const Key('shell.nav.artifacts'),
                icon: LucideIcons.package,
                label: '产物',
                shortcutHint: isCompact ? null : '${shortcutPrefix}4',
                revealShortcutHintsListenable: _shortcutHintsVisible,
                selected: layout.section == NavSection.artifacts,
                rowHeight: rowHeight,
                expandedInnerWidth: expandedInnerWidth,
                labelOpacity: labelOpacity,
                railOpacity: railOpacity,
                isFolded: isFolded,
                onTap: () => _navigateGuarded(
                  context,
                  alreadyActive: layout.section == NavSection.artifacts,
                  navigate: () => context
                      .read<ShellLayoutCubit>()
                      .selectSection(NavSection.artifacts),
                  onSelectItem: onSelectItem,
                ),
              ),
              _SidebarGroupHeader(label: '自动化', labelOpacity: labelOpacity),
              _SidebarNavEntryTile(
                tileKey: const Key('shell.nav.cron'),
                icon: LucideIcons.clock,
                label: '定时任务',
                count: cronActiveCount,
                shortcutHint: isCompact ? null : '${shortcutPrefix}5',
                revealShortcutHintsListenable: _shortcutHintsVisible,
                selected: layout.section == NavSection.cron,
                rowHeight: rowHeight,
                expandedInnerWidth: expandedInnerWidth,
                labelOpacity: labelOpacity,
                railOpacity: railOpacity,
                isFolded: isFolded,
                onTap: () => _navigateGuarded(
                  context,
                  alreadyActive: layout.section == NavSection.cron,
                  navigate: () => context
                      .read<ShellLayoutCubit>()
                      .selectSection(NavSection.cron),
                  onSelectItem: onSelectItem,
                ),
              ),
              _SidebarGroupHeader(label: '运行与记忆', labelOpacity: labelOpacity),
              _SidebarNavEntryTile(
                tileKey: const Key('shell.nav.decisions'),
                icon: LucideIcons.brain,
                label: '记忆',
                badgeCount: pendingPromotionCount,
                badgeKey: const Key('shell.nav.decisionsBadge'),
                badgeSemanticSuffix: '项待晋升',
                shortcutHint: isCompact ? null : '${shortcutPrefix}6',
                revealShortcutHintsListenable: _shortcutHintsVisible,
                selected: layout.section == NavSection.decisions,
                rowHeight: rowHeight,
                expandedInnerWidth: expandedInnerWidth,
                labelOpacity: labelOpacity,
                railOpacity: railOpacity,
                isFolded: isFolded,
                onTap: () => _navigateGuarded(
                  context,
                  alreadyActive: layout.section == NavSection.decisions,
                  navigate: () => context
                      .read<ShellLayoutCubit>()
                      .selectSection(NavSection.decisions),
                  onSelectItem: onSelectItem,
                ),
              ),
              const SizedBox(height: 2),
              _SidebarNavEntryTile(
                tileKey: const Key('shell.nav.observability'),
                icon: LucideIcons.activity,
                label: '健康与用量',
                badgeCount: healthAlertCount,
                badgeIsAlert: true,
                badgeKey: const Key('shell.nav.observabilityBadge'),
                badgeSemanticSuffix: '项健康告警',
                railDotKey: const Key('shell.nav.observabilityRailDot'),
                shortcutHint: isCompact ? null : '${shortcutPrefix}7',
                revealShortcutHintsListenable: _shortcutHintsVisible,
                selected: layout.section == NavSection.observability,
                rowHeight: rowHeight,
                expandedInnerWidth: expandedInnerWidth,
                labelOpacity: labelOpacity,
                railOpacity: railOpacity,
                isFolded: isFolded,
                onTap: () => _navigateGuarded(
                  context,
                  alreadyActive: layout.section == NavSection.observability,
                  navigate: () => context
                      .read<ShellLayoutCubit>()
                      .selectSection(NavSection.observability),
                  onSelectItem: onSelectItem,
                ),
              ),
            ],
          ),
        ),
        // Pinned bottom account / settings entry.
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(
            _kEdgeGap,
            8.0,
            _kEdgeGap,
            _kEdgeGap,
          ),
          child: AppTooltip(
            message:
                '设置与管理 (⌘,) · ${conn.user?.admin == true ? "管理员" : "成员"} · ${conn.hubReachable ? "已连接" : "未连接"} · ${conn.hubUrl}',
            tipAnchor: isFolded
                ? AlignmentDirectional.centerStart
                : Alignment.bottomCenter,
            childAnchor: isFolded
                ? AlignmentDirectional.centerEnd
                : Alignment.topCenter,
            child: _FocusableSidebarControl(
              key: const Key('shell.openSettingsButton'),
              minHeight: rowHeight,
              radius: _kControlRadius,
              semanticLabel:
                  '${conn.user?.login ?? "未登录"}，设置与管理，${conn.hubReachable ? "已连接" : "未连接"}',
              onTap: () => _navigateGuarded(
                context,
                alreadyActive: layout.section.isSettings,
                navigate: () => context.read<ShellLayoutCubit>().openSettings(),
                onSelectItem: onSelectItem,
              ),
              builder: (context, hovered, focused) {
                final avatarSlotSize = isCompact
                    ? _kCompactRowHeight
                    : _kDesktopRowHeight;
                final trailingExpandedWidth =
                    (expandedInnerWidth - avatarSlotSize).clamp(
                      0.0,
                      double.infinity,
                    );
                return Row(
                  children: [
                    SizedBox(
                      width: avatarSlotSize,
                      height: avatarSlotSize,
                      child: Center(
                        child: SizedBox(
                          width: _kDesktopRowHeight,
                          height: _kDesktopRowHeight,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Container(
                                width: _kDesktopRowHeight,
                                height: _kDesktopRowHeight,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: tokens.active,
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  _userInitial(conn.user?.login),
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.textSecondary,
                                  ),
                                ),
                              ),
                              PositionedDirectional(
                                end: 0,
                                bottom: 0,
                                child: StatusDot(
                                  dotKey: const Key('shell.hubStatusDot'),
                                  tone: conn.hubReachable
                                      ? StatusTone.success
                                      : StatusTone.attention,
                                  size: 9,
                                  colorOverride: conn.hubReachable
                                      ? tokens.statusSuccess
                                      : tokens.dangerText,
                                  border: BorderSide(
                                    color: tokens.canvas,
                                    width: 1.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: rowHeight),
                        child: ClipRect(
                          child: OverflowBox(
                            fit: OverflowBoxFit.deferToChild,
                            alignment: AlignmentDirectional.centerStart,
                            minWidth: trailingExpandedWidth,
                            maxWidth: trailingExpandedWidth,
                            child: Opacity(
                              opacity: labelOpacity,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 4,
                                ),
                                child: Row(
                                  children: [
                                    const SizedBox(width: 9),
                                    Expanded(
                                      child: Text(
                                        conn.user?.login ?? '未登录',
                                        maxLines: 1,
                                        softWrap: false,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          height: 1.35,
                                          fontWeight: FontWeight.w500,
                                          color: tokens.textPrimary,
                                        ),
                                      ),
                                    ),
                                    Padding(
                                      padding: const EdgeInsetsDirectional.only(
                                        end: 10,
                                      ),
                                      child: Icon(
                                        LucideIcons.settings,
                                        size: 16,
                                        color: tokens.textTertiary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ],
    );

    if (isCompact) {
      content = SafeArea(
        top: true,
        bottom: true,
        left: !isRtl,
        right: isRtl,
        child: content,
      );
    }

    return Semantics(
      role: SemanticsRole.navigation,
      container: true,
      explicitChildNodes: true,
      label: '主导航',
      child: content,
    );
  }

  Widget _buildPlansEntry(
    BuildContext context, {
    required ShellLayoutState layout,
    required PlansState plans,
    required List<PlanSummary> activePlans,
    required int plansNeedsAttention,
    required int plansUnreadTotal,
    String? shortcutHint,
    ValueListenable<bool>? revealShortcutHintsListenable,
    required double rowHeight,
    required double expandedInnerWidth,
    required double labelOpacity,
    required double railOpacity,
    required double expandProgress,
    required bool isFolded,
    required VoidCallback? onSelectItem,
  }) {
    final hasRailAttention = plansNeedsAttention > 0 || plansUnreadTotal > 0;
    final inPlansDetail =
        layout.section == NavSection.plans && plans.selectedPlanId != null;
    final plansSelected = layout.section == NavSection.plans && !inPlansDetail;

    if (isFolded && activePlans.isNotEmpty) {
      return AccessiblePopoverMenu(
        alignEnd: false,
        popupGap: 8,
        entriesBuilder: (_) => <SaMenuEntry>[
          SaMenuItem(
            key: const Key('shell.nav.plans.flyout.all'),
            icon: const Icon(LucideIcons.listChecks, size: 15),
            label: '查看全部计划',
            onSelected: () => _navigateGuarded(
              context,
              alreadyActive: layout.section == NavSection.plans,
              navigate: () {
                context.read<PlansBloc>().add(const PlanCleared());
                context.read<ShellLayoutCubit>().openPlans();
              },
              onSelectItem: onSelectItem,
            ),
          ),
          const SaMenuDivider(),
          for (final plan in activePlans.take(8))
            SaMenuItem(
              key: Key('shell.sidebar.plan.${plan.slug}'),
              selected: inPlansDetail && plans.selectedPlanId == plan.id,
              icon: StatusIcon(
                tone: planSummaryStatusTone(plan),
                live: plan.sessionActive,
                size: 14,
                slotSize: 16,
                iconOverride: planSummaryStatusIcon(plan),
              ),
              label: plan.title,
              onSelected: () => _navigateGuarded(
                context,
                alreadyActive: layout.section == NavSection.plans,
                navigate: () {
                  context.read<PlansBloc>().add(PlanSelected(plan.id));
                  context.read<ShellLayoutCubit>().openPlans();
                },
                onSelectItem: onSelectItem,
              ),
            ),
        ],
        triggerBuilder: (ctx, expanded, triggerFocusNode, toggle) =>
            _SidebarNavEntryTile(
              tileKey: const Key('shell.nav.plans'),
              focusNode: triggerFocusNode,
              menuExpanded: expanded,
              icon: LucideIcons.listChecks,
              label: '计划',
              count: activePlans.length,
              shortcutHint: shortcutHint,
              revealShortcutHintsListenable: revealShortcutHintsListenable,
              hasAttentionDot: hasRailAttention,
              attentionDotKey: const Key('shell.nav.plans.attentionDot'),
              selected: layout.section == NavSection.plans,
              rowHeight: rowHeight,
              expandedInnerWidth: expandedInnerWidth,
              labelOpacity: labelOpacity,
              railOpacity: railOpacity,
              isFolded: true,
              onTap: toggle,
            ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _SidebarNavEntryTile(
          tileKey: const Key('shell.nav.plans'),
          icon: LucideIcons.listChecks,
          label: '计划',
          count: activePlans.length,
          shortcutHint: shortcutHint,
          revealShortcutHintsListenable: revealShortcutHintsListenable,
          hasAttentionDot: !_plansExpanded && hasRailAttention,
          attentionDotKey: const Key('shell.nav.plans.attentionDot'),
          expandable: activePlans.isNotEmpty,
          expanded: _plansExpanded,
          expandToggleKey: const Key('shell.nav.plans.expandToggle'),
          onToggleExpand: _togglePlansExpanded,
          selected: plansSelected,
          rowHeight: rowHeight,
          expandedInnerWidth: expandedInnerWidth,
          labelOpacity: labelOpacity,
          railOpacity: railOpacity,
          isFolded: isFolded,
          onTap: () => _navigateGuarded(
            context,
            alreadyActive: layout.section == NavSection.plans,
            navigate: () {
              if (inPlansDetail) {
                context.read<PlansBloc>().add(const PlanCleared());
              }
              context.read<ShellLayoutCubit>().openPlans();
            },
            onSelectItem: onSelectItem,
          ),
        ),
        AnimatedDisclosure(
          clipKey: const Key('shell.sidebar.activePlansClip'),
          expanded: _plansExpanded && activePlans.isNotEmpty,
          heightFactorMultiplier: expandProgress,
          opacityMultiplier: labelOpacity,
          builder: (context) => Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 4),
            child: Column(
              key: const Key('shell.sidebar.activePlansList'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final plan in activePlans.take(8))
                  _SidebarActivePlanTile(
                    plan: plan,
                    unreadCount: plans.unreadCountForPlan(plan.id),
                    selected: inPlansDetail && plans.selectedPlanId == plan.id,
                    rowHeight: rowHeight,
                    expandedInnerWidth: expandedInnerWidth,
                    onTap: () => _navigateGuarded(
                      context,
                      alreadyActive: layout.section == NavSection.plans,
                      navigate: () {
                        context.read<PlansBloc>().add(PlanSelected(plan.id));
                        context.read<ShellLayoutCubit>().openPlans();
                      },
                      onSelectItem: onSelectItem,
                    ),
                  ),
                if (activePlans.length > 8)
                  _SidebarMorePlansRow(
                    overflowCount: activePlans.length - 8,
                    onTap: () => _navigateGuarded(
                      context,
                      alreadyActive: layout.section == NavSection.plans,
                      navigate: () {
                        context.read<PlansBloc>().add(const PlanCleared());
                        context.read<ShellLayoutCubit>().openPlans();
                      },
                      onSelectItem: onSelectItem,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

String _userInitial(String? login) {
  final trimmed = login?.trim() ?? '';
  if (trimmed.isEmpty) return '?';
  return trimmed.characters.first.toUpperCase();
}

/// Focusable sidebar control supporting Tab focus, Enter/Space activation,
/// hover highlight, `2px` inner focus ring, and explicit screen-reader semantics.
class _FocusableSidebarControl extends StatelessWidget {
  final double? width;
  final double minHeight;
  final double radius;
  final bool selected;
  final bool? expanded;
  final String? semanticLabel;
  final FocusNode? focusNode;
  final VoidCallback onTap;
  final Widget Function(BuildContext context, bool hovered, bool focused)
  builder;

  const _FocusableSidebarControl({
    super.key,
    this.width,
    required this.minHeight,
    required this.radius,
    this.selected = false,
    this.expanded,
    this.semanticLabel,
    this.focusNode,
    required this.onTap,
    required this.builder,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final borderRadius = BorderRadius.circular(radius);
    return FocusableInteractiveControl(
      focusNode: focusNode,
      onTap: onTap,
      selected: selected ? true : null,
      expanded: expanded,
      semanticLabel: semanticLabel,
      showFocusRing: false,
      builder: (context, hovered, focused) {
        final surface = SaAnimatedSurface(
          baseColor: tokens.canvas,
          color: selected
              ? tokens.active
              : hovered
              ? tokens.hover
              : null,
          borderWidth: 0,
          borderRadius: borderRadius,
          width: width,
          constraints: BoxConstraints(minHeight: minHeight),
          child: builder(context, hovered, focused),
        );
        if (!focused) return surface;
        return DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: borderRadius,
            border: Border.all(
              color: tokens.borderFocus,
              width: 2.0,
              strokeAlign: BorderSide.strokeAlignInside,
            ),
          ),
          child: surface,
        );
      },
    );
  }
}

String _shortcutPrefix(BuildContext context) =>
    isMacOsShortcutPlatform(context) ? '⌘' : 'Ctrl+';

bool _isPrimaryShortcutModifierPressed({required bool useMacShortcuts}) =>
    useMacShortcuts
    ? HardwareKeyboard.instance.isMetaPressed
    : HardwareKeyboard.instance.isControlPressed;

class _SidebarGroupHeader extends StatelessWidget {
  final String label;
  final double labelOpacity;

  const _SidebarGroupHeader({required this.label, required this.labelOpacity});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _kGroupHeaderHeight),
      child: Align(
        alignment: AlignmentDirectional.bottomStart,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(
            start: _kIconInnerPad,
            top: 4,
            bottom: 6,
          ),
          child: Opacity(
            opacity: labelOpacity,
            child: ExcludeSemantics(
              excluding: labelOpacity < 0.05,
              child: SemanticHeading(
                level: 2,
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: tokens.textTertiary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarNavEntryTile extends StatelessWidget {
  final Key tileKey;
  final IconData icon;
  final String label;
  final int count;
  final int badgeCount;
  final bool badgeIsAlert;
  final Key? badgeKey;
  final String? badgeSemanticSuffix;
  final Key? railDotKey;
  final String? shortcutHint;
  final ValueListenable<bool>? revealShortcutHintsListenable;
  final bool hasAttentionDot;
  final Key? attentionDotKey;
  final bool expandable;
  final bool expanded;
  final Key? expandToggleKey;
  final VoidCallback? onToggleExpand;
  final bool selected;
  final double rowHeight;
  final double expandedInnerWidth;
  final double labelOpacity;
  final double railOpacity;
  final bool isFolded;
  final FocusNode? focusNode;
  final bool? menuExpanded;
  final VoidCallback onTap;

  const _SidebarNavEntryTile({
    required this.tileKey,
    required this.icon,
    required this.label,
    this.count = 0,
    this.badgeCount = 0,
    this.badgeIsAlert = false,
    this.badgeKey,
    this.badgeSemanticSuffix,
    this.railDotKey,
    this.shortcutHint,
    this.revealShortcutHintsListenable,
    this.hasAttentionDot = false,
    this.attentionDotKey,
    this.expandable = false,
    this.expanded = false,
    this.expandToggleKey,
    this.onToggleExpand,
    required this.selected,
    required this.rowHeight,
    required this.expandedInnerWidth,
    required this.labelOpacity,
    required this.railOpacity,
    required this.isFolded,
    this.focusNode,
    this.menuExpanded,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final foreground = selected ? tokens.textPrimary : tokens.textSecondary;
    final hasAlertState = hasAttentionDot || (badgeIsAlert && badgeCount > 0);
    final showRailDot =
        railOpacity > 0.01 && (count > 0 || badgeCount > 0 || hasAttentionDot);
    final displayCount = badgeCount > 0 ? badgeCount : count;
    final baseTooltip = displayCount > 0 ? '$label ($displayCount)' : label;
    final tooltipParts = <String>[
      baseTooltip,
      ?shortcutHint,
      if (badgeCount > 0 && badgeSemanticSuffix != null)
        '$badgeCount $badgeSemanticSuffix'
      else if (hasAttentionDot)
        '有待处理提醒',
    ];
    final tooltipText = tooltipParts.join(' · ');
    final baseSemantic = badgeCount > 0 && badgeSemanticSuffix != null
        ? '$label，$badgeCount $badgeSemanticSuffix'
        : (count > 0 ? '$label，$count 项' : label);
    final semanticLabel = hasAttentionDot
        ? '$baseSemantic，有待处理提醒'
        : baseSemantic;
    final hint = shortcutHint;
    final revealListenable = revealShortcutHintsListenable;
    final canShowShortcutHint =
        hint != null &&
        revealListenable != null &&
        MediaQuery.textScalerOf(context).scale(1.0) <= 1.35;

    return AppTooltip(
      enabled: isFolded,
      message: tooltipText,
      tipAnchor: AlignmentDirectional.centerStart,
      childAnchor: AlignmentDirectional.centerEnd,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          _FocusableSidebarControl(
            key: tileKey,
            focusNode: focusNode,
            expanded: menuExpanded,
            minHeight: rowHeight,
            radius: _kControlRadius,
            selected: selected,
            semanticLabel: semanticLabel,
            onTap: onTap,
            builder: (context, hovered, focused) => ClipRRect(
              borderRadius: BorderRadius.circular(_kControlRadius),
              child: OverflowBox(
                fit: OverflowBoxFit.deferToChild,
                alignment: AlignmentDirectional.centerStart,
                minWidth: expandedInnerWidth,
                maxWidth: expandedInnerWidth,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    _kIconInnerPad,
                    4,
                    10,
                    4,
                  ),
                  child: Row(
                    children: [
                      Icon(icon, size: _kIconSize, color: foreground),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Opacity(
                          opacity: labelOpacity,
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  label,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    height: 1.25,
                                    leadingDistribution:
                                        TextLeadingDistribution.even,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: foreground,
                                  ),
                                ),
                              ),
                              if (hasAttentionDot) ...[
                                KeyedSubtree(
                                  key: attentionDotKey,
                                  child: StatusDot(
                                    tone: StatusTone.attention,
                                    size: 6,
                                    colorOverride: tokens.dangerText,
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                              if (badgeCount > 0)
                                // live-region-static
                                Container(
                                  key: badgeKey,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badgeIsAlert
                                        ? tokens.dangerSurface
                                        : tokens.elevated,
                                    border: badgeIsAlert
                                        ? null
                                        : Border.all(
                                            color: tokens.borderSubtle,
                                          ),
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radiusFull,
                                    ),
                                  ),
                                  child: ExcludeSemantics(
                                    child: Text(
                                      badgeCount > 99 ? '99+' : '$badgeCount',
                                      style: TextStyle(
                                        color: badgeIsAlert
                                            ? tokens.dangerText
                                            : tokens.textSecondary,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w600,
                                        height: 1.2,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                )
                              else if (count > 0)
                                Text(
                                  '$count',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    height: 1.25,
                                    leadingDistribution:
                                        TextLeadingDistribution.even,
                                    color: tokens.textTertiary,
                                  ),
                                ),
                              if (canShowShortcutHint)
                                ValueListenableBuilder<bool>(
                                  valueListenable: revealListenable,
                                  builder: (context, visible, _) {
                                    if (!visible) {
                                      return const SizedBox.shrink();
                                    }
                                    return Padding(
                                      padding: EdgeInsetsDirectional.only(
                                        start: (badgeCount > 0 || count > 0)
                                            ? 6
                                            : 8,
                                      ),
                                      child: Text(
                                        hint,
                                        maxLines: 1,
                                        softWrap: false,
                                        style: TextStyle(
                                          fontSize: 11,
                                          height: 1.25,
                                          leadingDistribution:
                                              TextLeadingDistribution.even,
                                          color: tokens.textTertiary,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              if (expandable && onToggleExpand != null)
                                const SizedBox(width: 24),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (expandable &&
              onToggleExpand != null &&
              !isFolded &&
              labelOpacity > 0.01)
            PositionedDirectional(
              end: 6,
              top: 0,
              bottom: 0,
              child: Center(
                child: Opacity(
                  opacity: labelOpacity,
                  child: FocusableInteractiveControl(
                    key: expandToggleKey,
                    onTap: onToggleExpand,
                    expanded: expanded,
                    semanticLabel: expanded ? '收起$label' : '展开$label',
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    child: MinTargetBox(
                      child: AnimatedDisclosureChevron(
                        expanded: expanded,
                        size: 14,
                        color: tokens.textTertiary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (showRailDot)
            PositionedDirectional(
              top: 6,
              end: 6,
              child: IgnorePointer(
                child: Opacity(
                  opacity: railOpacity,
                  child: StatusDot(
                    dotKey: railDotKey,
                    tone: hasAlertState
                        ? StatusTone.attention
                        : StatusTone.muted,
                    size: 6,
                    colorOverride: hasAlertState
                        ? tokens.dangerText
                        : tokens.textTertiary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SidebarActivePlanTile extends StatelessWidget {
  final PlanSummary plan;
  final int unreadCount;
  final bool selected;
  final double rowHeight;
  final double expandedInnerWidth;
  final VoidCallback onTap;

  const _SidebarActivePlanTile({
    required this.plan,
    required this.unreadCount,
    required this.selected,
    required this.rowHeight,
    required this.expandedInnerWidth,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final foreground = selected ? tokens.textPrimary : tokens.textSecondary;
    final ts = plan.updatedAt > 0 ? plan.updatedAt : plan.createdAt;
    final elapsed = ts >= 1000000000000 ? formatCompactElapsed(ts) : null;
    final projectName = plan.project?.trim();
    final needsAttention =
        !plan.isSnoozed &&
        (plan.status.needsPerson || plan.needsAttentionCount > 0);
    final titleStyle = TextStyle(
      fontSize: 12.5,
      height: 1.0,
      leadingDistribution: TextLeadingDistribution.even,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
      color: foreground,
    );
    final dotKey = plan.sessionActive
        ? Key('shell.sidebar.plan.${plan.slug}.working')
        : needsAttention
        ? Key('shell.sidebar.plan.${plan.slug}.attention')
        : null;
    final tooltipParts = <String>[
      plan.status.label,
      if (plan.totalTaskCount > 0)
        '已完成 ${plan.completedTaskCount}/${plan.totalTaskCount} 任务'
      else if (plan.stepCount > 0)
        '${plan.stepCount} 个步骤',
      if (projectName != null && projectName.isNotEmpty) '@$projectName',
    ];

    // Match _SidebarNavEntryTile: lay the row out at its expanded width and clip
    // during the 580ms fold animation so shrinking the sidebar never overflows.
    // The control sits 14px inside the list slot, so its expanded width is
    // expandedInnerWidth - 14.
    final tileInnerWidth = (expandedInnerWidth - 14).clamp(0.0, 600.0);

    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 14, top: 1, bottom: 1),
      child: AppTooltip(
        message: tooltipParts.join(' · '),
        child: _FocusableSidebarControl(
          key: Key('shell.sidebar.plan.${plan.slug}'),
          minHeight: rowHeight,
          radius: _kControlRadius,
          selected: selected,
          semanticLabel: plan.title,
          onTap: onTap,
          builder: (context, hovered, focused) => ClipRRect(
            borderRadius: BorderRadius.circular(_kControlRadius),
            child: OverflowBox(
              fit: OverflowBoxFit.deferToChild,
              alignment: AlignmentDirectional.centerStart,
              minWidth: tileInnerWidth,
              maxWidth: tileInnerWidth,
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(9, 4, 8, 4),
                child: Row(
                  children: [
                    StatusIcon(
                      tone: planSummaryStatusTone(plan),
                      live: plan.sessionActive,
                      size: 16,
                      slotSize: _kIconSize,
                      iconKey: dotKey,
                      iconOverride: planSummaryStatusIcon(plan),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        plan.title,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                    ),
                    if (unreadCount > 0) ...[
                      const SizedBox(width: 6),
                      Container(
                        key: Key('shell.sidebar.plan.${plan.slug}.unread'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colors.primary,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusFull,
                          ),
                        ),
                        child: Text(
                          unreadCount > 99 ? '99+' : '$unreadCount',
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: theme.colors.primaryForeground,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            height: 1.2,
                            leadingDistribution: TextLeadingDistribution.even,
                          ),
                        ),
                      ),
                    ] else if (elapsed != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        elapsed,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.25,
                          leadingDistribution: TextLeadingDistribution.even,
                          color: tokens.textTertiary,
                          fontFeatures: const [FontFeature.tabularFigures()],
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
    );
  }
}

class _SidebarMorePlansRow extends StatelessWidget {
  final int overflowCount;
  final VoidCallback onTap;

  const _SidebarMorePlansRow({
    required this.overflowCount,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 22, top: 2, bottom: 2),
      child: _FocusableSidebarControl(
        key: const Key('shell.sidebar.activePlans.more'),
        minHeight: 28,
        radius: _kInnerClearRadius,
        semanticLabel: '还有 $overflowCount 个活跃计划',
        onTap: onTap,
        builder: (context, hovered, focused) => Align(
          alignment: AlignmentDirectional.centerStart,
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 6,
              vertical: 4,
            ),
            child: Text(
              '还有 $overflowCount 个活跃计划…',
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: tokens.textTertiary),
            ),
          ),
        ),
      ),
    );
  }
}
