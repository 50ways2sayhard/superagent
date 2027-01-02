import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/platform/macos_window_chrome.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/widgets/accessible_popover.dart';
import '../../connect/state/connection_bloc.dart';
import '../../git_diff/state/review_comment.dart';
import '../../governance/state/governance_bloc.dart';
import '../../governance/ui/shared/governance_unsaved_guard.dart';
import '../../main_session/state/main_session_bloc.dart';
import '../../plans/state/plans_bloc.dart';
import '../../terminal/adapter/terminal_adapter.dart';
import '../../tickets/state/artifact_search_query.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import '../../tickets/ui/board/board_create_task_dialog.dart';
import '../../tickets/ui/inspector/artifact_detail_dialog.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../state/attention_summary.dart';
import '../state/quick_search_results.dart';
import 'center/project_mention.dart';
import '../state/right_dock_cubit.dart';
import '../state/shell_layout_cubit.dart';
import 'ui_action_coordinator.dart';
import 'deep_link_coordinator.dart';
import 'desktop_notification_coordinator.dart';
import 'center/center_stage_pane.dart';
import 'center/workbench_composer.dart';
import 'chrome/banners.dart';
import 'dialogs/keyboard_shortcuts_dialog.dart';
import 'dialogs/quick_search_overlay.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/modal_overlay_shell.dart';
import '../../../core/platform/shortcut_platform.dart';
import 'dock/animated_right_dock_slot.dart';
import 'dock/right_dock_pane.dart';
import 'sidebar/divided_sidebar_slot.dart';
import 'sidebar/left_sidebar_pane.dart';

/// Builds a context-aware document title for the shell [Title] widget
/// (WCAG 2.2 SC 2.4.2). Includes the active plan title, open ticket identifier
/// or title, work board mode, or settings prefix alongside the app name.
String buildShellDocumentTitle({
  required NavSection section,
  String boardViewMode = 'kanban',
  String? activePlanTitle,
  String? openTicketLabel,
  String? openTicketTitle,
}) {
  const appName = 'SuperAgent';
  if (section.isSettings) {
    final label = section.label.trim();
    return label.isEmpty ? '设置 - $appName' : '设置 · $label - $appName';
  }
  if (section == NavSection.plans) {
    final planTitle = activePlanTitle?.trim();
    if (planTitle != null && planTitle.isNotEmpty) {
      return '$planTitle · 计划 - $appName';
    }
    return '计划 - $appName';
  }
  if (section == NavSection.work) {
    final ticketTitle = openTicketTitle?.trim();
    final ticketLabel = openTicketLabel?.trim();
    if (ticketTitle != null && ticketTitle.isNotEmpty) {
      final prefix =
          ticketLabel != null &&
              ticketLabel.isNotEmpty &&
              !ticketTitle.contains(ticketLabel)
          ? '$ticketLabel $ticketTitle'
          : ticketTitle;
      return '$prefix · 任务 - $appName';
    }
    if (ticketLabel != null && ticketLabel.isNotEmpty) {
      return '$ticketLabel · 任务 - $appName';
    }
    final modeLabel = boardViewMode == 'list' ? '列表' : '看板';
    return '任务 · $modeLabel - $appName';
  }
  final sectionLabel = section.label.trim();
  return sectionLabel.isEmpty ? appName : '$sectionLabel - $appName';
}

/// LobeHub-style multi-column responsive shell supporting Desktop, Web, and Mobile.
class LobeShellView extends StatefulWidget {
  const LobeShellView({super.key});

  @override
  State<LobeShellView> createState() => _LobeShellViewState();
}

class _LobeShellViewState extends State<LobeShellView> {
  bool _terminalFocused = false;
  bool _sidebarAnimating = false;
  bool _rightDockAnimating = false;
  bool _quickSearchOpen = false;
  bool _shortcutsDialogOpen = false;
  bool _quickSearchRestoreFocusOnClose = true;
  bool _isCurrentRoute = true;
  final FocusScopeNode _shellFocusScopeNode = FocusScopeNode(
    debugLabel: 'shell.focusScope',
  );
  final FocusNode _searchFocusNode = FocusNode();
  final FocusNode _foldButtonFocusNode = FocusNode(
    debugLabel: 'shell.foldSidebar',
  );
  final FocusNode _mobileDrawerButtonFocusNode = FocusNode(
    debugLabel: 'shell.mobileDrawerTrigger',
  );
  final FocusNode _mainContentFocusNode = FocusNode(
    debugLabel: 'shell.mainContent',
  );
  final WorkbenchComposerController _composerController =
      WorkbenchComposerController();
  final ValueNotifier<double> _centerComposerHeight = ValueNotifier<double>(0);
  Stream<UiActionEvent>? _subscribedUiActions;
  StreamSubscription<UiActionEvent>? _uiActionsSub;
  final Set<String> _handledUiActionIds = <String>{};
  WindowSizeClass _lastSizeClass = WindowSizeClass.expanded;
  bool _lastSidebarVisuallyOpen = true;
  bool _lastShowSidebar = true;

  void _syncUiActionSubscription(Stream<UiActionEvent>? stream) {
    if (identical(stream, _subscribedUiActions)) return;
    unawaited(_uiActionsSub?.cancel());
    _uiActionsSub = null;
    _subscribedUiActions = stream;
    if (stream == null) return;
    _uiActionsSub = stream.listen((action) {
      if (!mounted) return;
      if (action.actionId.isNotEmpty &&
          !_handledUiActionIds.add(action.actionId)) {
        return;
      }
      if (_handledUiActionIds.length > 200) {
        _handledUiActionIds.remove(_handledUiActionIds.first);
      }
      UiActionCoordinator.dispatch(context, action, sizeClass: _lastSizeClass);
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_isCurrentRoute ||
          !_shellFocusScopeNode.canRequestFocus) {
        return;
      }
      final primary = FocusManager.instance.primaryFocus;
      if (primary == null ||
          (primary != _shellFocusScopeNode &&
              !primary.ancestors.contains(_shellFocusScopeNode))) {
        _shellFocusScopeNode.requestFocus();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isCurrentRoute = ModalRoute.isCurrentOf(context) ?? true;
    final connBloc = context.read<ConnectionBloc>();
    _syncUiActionSubscription(
      connBloc.state.isConnected ? connBloc.uiActions : null,
    );
    if (connBloc.state.isConnected) {
      context.read<ShellLayoutCubit>().setActiveUser(
        connBloc.state.user?.login,
      );
    }
  }

  @override
  void dispose() {
    _uiActionsSub?.cancel();
    _shellFocusScopeNode.dispose();
    _searchFocusNode.dispose();
    _foldButtonFocusNode.dispose();
    _mobileDrawerButtonFocusNode.dispose();
    _mainContentFocusNode.dispose();
    _composerController.dispose();
    _centerComposerHeight.dispose();
    super.dispose();
  }

  /// Formats a file mention, preferring a project-relative path when [path]
  /// belongs to the named local project. The project token is what lets the
  /// Hub resolve that relative path unambiguously.
  String _fileMentionLine(
    String path, {
    String? projectName,
    bool includeProject = true,
  }) {
    return fileMentionLine(
      path,
      projectName: projectName,
      includeProject: includeProject,
      projects: context.read<GovernanceBloc>().state.projects,
    );
  }

  void _insertFileMention(String path, {String? projectName}) {
    final alreadyHasProject =
        projectName != null &&
        projectName.isNotEmpty &&
        _composerController.textController.text.contains('@$projectName');
    final token = _fileMentionLine(
      path,
      projectName: projectName,
      includeProject: !alreadyHasProject,
    );
    if (token.isEmpty) return;
    _composerController.insertToken('$token ');
  }

  void _quoteFromFile(
    String selectedText, {
    required String filePath,
    String? projectName,
  }) {
    final mentionLine = _fileMentionLine(filePath, projectName: projectName);
    if (mentionLine.isEmpty) return;
    // Keep the mention line outside the Markdown quote block. The Hub parser
    // would technically still see `@file:` after `> `, but the draft should
    // present the attachment as an instruction and only the excerpt as quoted
    // evidence.
    _composerController.insertFileQuote(
      mentionLine: mentionLine,
      quoteText: selectedText,
    );
  }

  bool _sendReviewBatch(
    BuildContext toastContext,
    String message, {
    DiffPromptKind kind = DiffPromptKind.reviewBatch,
  }) {
    final trimmed = message.trim();
    if (trimmed.isEmpty) return false;
    String toastMessage(String planLabel, String ticketLabel, bool workbench) {
      return switch (kind) {
        DiffPromptKind.ciFixRequest =>
          workbench
              ? '已将 CI 修复请求插入工作台输入框'
              : (planLabel.isNotEmpty
                    ? '已发送 CI 修复请求到计划「$planLabel」'
                    : '已发送 CI 修复请求到任务 $ticketLabel'),
        DiffPromptKind.aiReviewRequest =>
          workbench
              ? '已将 AI 代码评审请求插入工作台输入框'
              : (planLabel.isNotEmpty
                    ? '已发送 AI 代码评审请求到计划「$planLabel」'
                    : '已发送 AI 代码评审请求到任务 $ticketLabel'),
        DiffPromptKind.reviewBatch =>
          workbench
              ? '已将评审意见插入工作台输入框'
              : (planLabel.isNotEmpty
                    ? '已发送评审意见到计划「$planLabel」'
                    : '已发送评审意见到任务 $ticketLabel'),
      };
    }

    final ticket = toastContext.read<TicketDetailBloc?>()?.state.ticket;
    final mainSession = toastContext.read<MainSessionBloc?>();
    final plansBloc = toastContext.read<PlansBloc?>();
    final plansState = plansBloc?.state;
    final layoutCubit = toastContext.read<ShellLayoutCubit?>();
    final activeTab = toastContext.read<RightDockCubit?>()?.state.activeTab;
    final diffPlanId = activeTab?.kind == RightPanelTabKind.diff
        ? activeTab?.diffPlanId
        : null;
    final viewingPlans = layoutCubit?.state.section == NavSection.plans;
    final target = resolveDiffReviewTarget(
      diffPlanId: diffPlanId,
      activePlanDetail: plansState?.detail,
      knownPlans: plansState?.plans ?? const [],
      viewingPlans: viewingPlans,
      activeTicket: ticket,
    );
    switch (target.kind) {
      case DiffReviewTargetKind.plan:
        if (plansBloc != null &&
            target.planId != null &&
            target.planSlug != null) {
          plansBloc.add(
            PlanMessageSubmitted(
              planId: target.planId!,
              planSlug: target.planSlug!,
              text: trimmed,
              project: target.planProject,
            ),
          );
          final planLabel =
              target.planTitle ?? target.planSlug ?? '${target.planId}';
          ActionToastScope.maybeOf(toastContext)
              ?.showInfo(toastMessage(planLabel, '', false));
          return true;
        }
      case DiffReviewTargetKind.ticket:
        if (mainSession != null && target.ticketId != null) {
          mainSession.add(
            MainSessionReplySubmitted(
              ticketId: target.ticketId!,
              text: trimmed,
            ),
          );
          final ticketLabel = target.ticketLabel ?? target.ticketId!;
          ActionToastScope.maybeOf(toastContext)
              ?.showInfo(toastMessage('', ticketLabel, false));
          return true;
        }
      case DiffReviewTargetKind.workbench:
        break;
    }
    if (layoutCubit != null &&
        layoutCubit.state.section != NavSection.workbench) {
      layoutCubit.selectSection(NavSection.workbench);
    }
    _composerController.insertPlainBlockAtCaret(trimmed);
    ActionToastScope.maybeOf(toastContext)
        ?.showInfo(toastMessage('', '', true));
    return true;
  }

  void _openQuickSearch(BuildContext context) {
    final detailBloc = context.read<TicketDetailBloc?>();
    if (detailBloc != null &&
        !detailBloc.state.loadingGlobalDeliverables &&
        ((!detailBloc.state.globalDeliverablesLoaded &&
                detailBloc.state.globalDeliverables.isEmpty) ||
            detailBloc.state.globalDeliverablesStale)) {
      detailBloc.add(const GlobalDeliverablesRequested());
    }
    if (!_quickSearchOpen) {
      setState(() {
        _quickSearchRestoreFocusOnClose = true;
        _quickSearchOpen = true;
      });
    }
  }

  void _closeQuickSearch({bool restoreFocus = true}) {
    if (!_quickSearchOpen) return;
    setState(() {
      _quickSearchRestoreFocusOnClose = restoreFocus;
      _quickSearchOpen = false;
    });
  }

  Future<void> _handleQuickSearchSelectTicket(
    BuildContext context,
    TicketSummary ticket,
  ) async {
    _closeQuickSearch(restoreFocus: false);
    openTicketInRightPanel(context, ticket.id);
  }

  Future<void> _handleQuickSearchSelectPlan(
    BuildContext context,
    PlanSummary plan,
  ) async {
    _closeQuickSearch(restoreFocus: false);
    final cubit = context.read<ShellLayoutCubit>();
    if (cubit.state.section != NavSection.work) {
      final proceed = await confirmDiscardBeforeGovernanceNavigation(context);
      if (!proceed || !mounted || !context.mounted) return;
    }
    context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
    cubit.openWork(mode: 'plans');
    context.read<PlansBloc?>()?.add(PlanSelected(plan.id));
  }

  Future<void> _handleQuickSearchSelectDeliverable(
    BuildContext context,
    DeliverableView deliverable,
  ) async {
    _closeQuickSearch(restoreFocus: false);
    final cubit = context.read<ShellLayoutCubit>();
    if (cubit.state.section != NavSection.work) {
      final proceed = await confirmDiscardBeforeGovernanceNavigation(context);
      if (!proceed || !mounted || !context.mounted) return;
    }
    context.read<PlansBloc?>()?.add(const PlanCleared());
    context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
    cubit.openWork(mode: 'artifacts');
    final board = context.read<TicketBoardCubit?>()?.state;
    final resolvedProject = resolveDeliverableProject(
      deliverable,
      tickets: board?.tickets,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showArtifactDetailDialog(
        this.context,
        deliverable,
        onOpenFilePath: (p) => openArtifactFileInDock(
          this.context,
          deliverable,
          p,
          project: resolvedProject,
        ),
        onJumpToSource: deliverable.canJumpToSource
            ? () => jumpToArtifactSource(this.context, deliverable)
            : null,
        onJumpToPlan: (deliverable.hasSourceTicket && deliverable.hasSourcePlan)
            ? () => jumpToArtifactPlan(this.context, deliverable)
            : null,
      );
    });
  }

  Future<void> _handleQuickSearchApplyToWork(
    BuildContext context,
    String query,
  ) async {
    _closeQuickSearch(restoreFocus: false);
    final cubit = context.read<ShellLayoutCubit>();
    if (cubit.state.section != NavSection.work &&
        cubit.state.section != NavSection.plans &&
        cubit.state.section != NavSection.artifacts) {
      final proceed = await confirmDiscardBeforeGovernanceNavigation(context);
      if (!proceed || !mounted || !context.mounted) return;
    }
    final layout = cubit.state;
    if (layout.section == NavSection.artifacts) {
      context.read<TicketBoardCubit?>()?.artifactsSearchChanged(query);
      context.read<PlansBloc?>()?.add(const PlanCleared());
      context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
      cubit.selectSection(NavSection.artifacts);
    } else if (layout.section == NavSection.plans) {
      context.read<PlansBloc?>()?.add(PlanFilterChanged(searchQuery: query));
      context.read<PlansBloc?>()?.add(const PlanCleared());
      context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
      cubit.openPlans();
    } else {
      context.read<TicketBoardCubit?>()?.searchChanged(query);
      context.read<PlansBloc?>()?.add(const PlanCleared());
      context.read<TicketDetailBloc?>()?.add(const TicketPanelClosed());
      cubit.openWork();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchFocusNode.canRequestFocus) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  void _closeMobileDrawerAndRestoreFocus(BuildContext context) {
    final cubit = context.read<ShellLayoutCubit>();
    if (!cubit.state.mobileDrawerOpen) return;
    cubit.closeMobileDrawer();
  }

  void _openMobileDrawer(BuildContext context) {
    context.read<ShellLayoutCubit>().openMobileDrawer();
  }

  void _toggleRightDock(BuildContext context) {
    context.read<ShellLayoutCubit>().toggleRightInspector(
      sizeClass: _lastSizeClass,
    );
  }

  void _openNewTerminalTab(BuildContext context) {
    final dockCubit = context.read<RightDockCubit?>();
    if (dockCubit == null) return;
    final toast = ActionToastScope.maybeOf(context);
    if (!kTerminalNativeSupported) {
      toast?.showInfo('当前 Web 端暂不支持内置终端');
      return;
    }
    final isAdmin = context.read<ConnectionBloc?>()?.state.user?.admin == true;
    if (!isAdmin) {
      toast?.showError('新建终端仅管理员可用');
      return;
    }
    if (!dockCubit.state.canAddTerminalTab) {
      toast?.showInfo('已达终端标签上限 (${RightDockState.maxTerminalTabs})');
      return;
    }
    final boardState = context.read<TicketBoardCubit?>()?.state;
    final detailState = context.read<TicketDetailBloc?>()?.state;
    final govState = context.read<GovernanceBloc?>()?.state;
    final selectedTicket = boardState?.summaryById(detailState?.openTicketId);
    final dockCtx = resolveDefaultDockContext(
      selectedTicket: selectedTicket,
      selectedProjectScope: boardState?.selectedProjectScope,
      projects: govState?.projects ?? const [],
    );
    dockCubit.openTerminalTab(
      cwd: dockCtx.path,
      projectName: dockCtx.projectName,
    );
    context.read<ShellLayoutCubit>().openInspector(sizeClass: _lastSizeClass);
  }

  void _openPreviewTab(BuildContext context) {
    final dockCubit = context.read<RightDockCubit?>();
    if (dockCubit == null) return;
    final boardState = context.read<TicketBoardCubit?>()?.state;
    final detailState = context.read<TicketDetailBloc?>()?.state;
    final govState = context.read<GovernanceBloc?>()?.state;
    final selectedTicket = boardState?.summaryById(detailState?.openTicketId);
    final dockCtx = resolveDefaultDockContext(
      selectedTicket: selectedTicket,
      selectedProjectScope: boardState?.selectedProjectScope,
      projects: govState?.projects ?? const [],
    );
    final hasWorkspaceContext =
        (dockCtx.path != null && dockCtx.path!.trim().isNotEmpty) ||
        (dockCtx.projectName != null && dockCtx.projectName!.trim().isNotEmpty);
    if (!hasWorkspaceContext) {
      final existing = dockCubit.state.tabs
          .where((t) => t.kind == RightPanelTabKind.preview)
          .firstOrNull;
      if (existing != null) {
        dockCubit.selectTab(existing.id);
        context.read<ShellLayoutCubit>().openInspector(
          sizeClass: _lastSizeClass,
        );
        return;
      }
    }
    final opened = dockCubit.openPreviewTab(
      rootPath: dockCtx.path,
      projectName: dockCtx.projectName,
    );
    if (opened == null) {
      final existing = dockCubit.state.tabs
          .where((t) => t.kind == RightPanelTabKind.preview)
          .firstOrNull;
      if (existing != null) {
        dockCubit.selectTab(existing.id);
      } else {
        ActionToastScope.maybeOf(context)
            ?.showInfo('已达工作区标签上限 (${RightDockState.maxDynamicTabs})');
        return;
      }
    }
    context.read<ShellLayoutCubit>().openInspector(sizeClass: _lastSizeClass);
  }

  Future<void> _focusMainComposer(BuildContext context) async {
    final cubit = context.read<ShellLayoutCubit>();
    if (cubit.state.section != NavSection.workbench) {
      final proceed = await confirmDiscardBeforeGovernanceNavigation(context);
      if (!proceed || !mounted || !context.mounted) return;
      cubit.selectSection(NavSection.workbench);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _composerController.requestFocus();
      }
    });
  }

  void _toggleTheme(BuildContext context) {
    context.read<ShellLayoutCubit>().toggleThemeMode(
      platformBrightness: MediaQuery.platformBrightnessOf(context),
    );
  }

  void _openCreateTicket(BuildContext context) {
    final gov = context.read<GovernanceBloc?>()?.state;
    final board = context.read<TicketBoardCubit?>()?.state;
    if (gov == null || board == null) return;
    unawaited(
      showBoardCreateTaskDialog(
        context,
        gov: gov,
        existingTickets: board.tickets,
      ),
    );
  }

  void _toggleShortcutsDialog(BuildContext context) {
    if (_quickSearchOpen) {
      _closeQuickSearch(restoreFocus: false);
    }
    if (_shortcutsDialogOpen) {
      Navigator.of(context).maybePop();
      return;
    }
    _shortcutsDialogOpen = true;
    final isAdmin = context.read<ConnectionBloc?>()?.state.user?.admin == true;
    final canAddTerminal =
        context.read<RightDockCubit?>()?.state.canAddTerminalTab ?? false;
    unawaited(
      showKeyboardShortcutsDialog(
        context,
        canCreateTerminal:
            kTerminalNativeSupported && isAdmin && canAddTerminal,
      ).whenComplete(() {
        if (mounted) {
          _shortcutsDialogOpen = false;
        }
      }),
    );
  }

  void _handleExecuteQuickSearchCommand(
    BuildContext context,
    QuickSearchCommand command,
  ) {
    _closeQuickSearch(restoreFocus: false);
    switch (command.id) {
      case QuickSearchCommandId.toggleRightDock:
        _toggleRightDock(context);
      case QuickSearchCommandId.newTerminalTab:
        _openNewTerminalTab(context);
      case QuickSearchCommandId.openPreviewTab:
        _openPreviewTab(context);
      case QuickSearchCommandId.focusComposer:
        _focusMainComposer(context);
      case QuickSearchCommandId.toggleTheme:
        _toggleTheme(context);
      case QuickSearchCommandId.toggleSidebar:
        _handleFoldShortcut(context);
      case QuickSearchCommandId.openSettings:
        unawaited(() async {
          final cubit = context.read<ShellLayoutCubit>();
          if (!cubit.state.section.isSettings) {
            final proceed = await confirmDiscardBeforeGovernanceNavigation(
              context,
            );
            if (!proceed || !context.mounted) return;
          }
          cubit.openSettings();
        }());
      case QuickSearchCommandId.createTicket:
        _openCreateTicket(context);
      case QuickSearchCommandId.showShortcuts:
        _toggleShortcutsDialog(context);
    }
  }

  void _handleFoldShortcut(BuildContext context) {
    if (_lastSizeClass == WindowSizeClass.compact) {
      final cubit = context.read<ShellLayoutCubit>();
      if (cubit.state.mobileDrawerOpen) {
        _closeMobileDrawerAndRestoreFocus(context);
      } else {
        _openMobileDrawer(context);
      }
      return;
    }
    if (!_lastShowSidebar) return;
    context.read<ShellLayoutCubit>().toggleLeftSidebar(
      currentlyVisuallyOpen: _lastSidebarVisuallyOpen,
    );
  }

  void _handleSidebarAnimatingChanged(bool animating) {
    if (_sidebarAnimating != animating && mounted) {
      setState(() => _sidebarAnimating = animating);
    }
  }

  void _handleRightDockAnimatingChanged(bool animating) {
    if (_rightDockAnimating != animating && mounted) {
      setState(() => _rightDockAnimating = animating);
    }
  }

  void _handleCenterComposerHeightChanged(double height) {
    if (!mounted) return;
    if ((height - _centerComposerHeight.value).abs() > 0.5) {
      _centerComposerHeight.value = height;
    }
  }

  void _focusMainContent() {
    if (!mounted) return;
    if (_mainContentFocusNode.canRequestFocus) {
      _mainContentFocusNode.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<ConnectionBloc, HubConnectionState>(
      listener: (context, conn) {
        _syncUiActionSubscription(
          conn.isConnected ? context.read<ConnectionBloc>().uiActions : null,
        );
        if (conn.isConnected) {
          context.read<ShellLayoutCubit>().setActiveUser(conn.user?.login);
        }
      },
      child: BlocBuilder<ShellLayoutCubit, ShellLayoutState>(
        builder: (context, layout) {
          return _ShellDocumentTitle(
            layout: layout,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final showLeftList = primaryNavSections.contains(
                  layout.section,
                );
                final viewport = ShellViewportLayout.resolve(
                  layout: layout,
                  maxWidth: constraints.maxWidth,
                  showLeftList: showLeftList,
                );
                final sizeClass = viewport.sizeClass;
                if (_lastSizeClass != sizeClass) {
                  _lastSizeClass = sizeClass;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) {
                      context
                          .read<ShellLayoutCubit>()
                          .clearSidebarAutoFoldOverride();
                    }
                  });
                }
                _lastShowSidebar = viewport.showSidebar;
                _lastSidebarVisuallyOpen =
                    viewport.sidebarOpen || viewport.sidebarAsOverlay;
                final toastStartInset =
                    sizeClass != WindowSizeClass.compact && viewport.showSidebar
                    ? viewport.sidebarWidth + 1.0
                    : 0.0;
                final toastEndInset =
                    sizeClass != WindowSizeClass.compact &&
                        viewport.rightDockVisible &&
                        !viewport.rightDockAsOverlay
                    ? viewport.rightDockWidth + 1.0
                    : 0.0;
                final compactNavInset = sizeClass == WindowSizeClass.compact
                    ? 64.0
                    : 0.0;
                final hasCenterComposer =
                    layout.section == NavSection.workbench;
                return ValueListenableBuilder<double>(
                  valueListenable: _centerComposerHeight,
                  builder: (context, composerHeight, child) {
                    final composerInset = hasCenterComposer
                        ? math.max(composerHeight, 108.0)
                        : 0.0;
                    return ActionToastHost(
                      bottomInset: compactNavInset + composerInset,
                      startInset: toastStartInset,
                      endInset: toastEndInset,
                      child: child!,
                    );
                  },
                  child: GovernanceEditorGuardHost(
                    child: _RightDockContextSync(
                      sizeClass: sizeClass,
                      child: DesktopNotificationCoordinator(
                        onBeforeNavigate: () =>
                            _closeQuickSearch(restoreFocus: false),
                        child: DeepLinkCoordinator(
                          onBeforeNavigate: () =>
                              _closeQuickSearch(restoreFocus: false),
                          child: TicketActionOutcomeListener(
                            child: Builder(
                              builder: (toastCtx) => _ShellShortcutsScope(
                                terminalFocused: _terminalFocused,
                                rightInspectorOpen: viewport.rightDockVisible,
                                quickSearchOpen: _quickSearchOpen,
                                sizeClass: sizeClass,
                                onFocusSearch: () => _openQuickSearch(toastCtx),
                                onToggleSidebar: () =>
                                    _handleFoldShortcut(toastCtx),
                                onToggleRightDock: () =>
                                    _toggleRightDock(toastCtx),
                                onNewTerminalTab: () =>
                                    _openNewTerminalTab(toastCtx),
                                onFocusComposer: () =>
                                    _focusMainComposer(toastCtx),
                                onToggleShortcutsHelp: () =>
                                    _toggleShortcutsDialog(toastCtx),
                                child: FocusScope(
                                  node: _shellFocusScopeNode,
                                  autofocus: true,
                                  child: ModalOverlayShell(
                                    active: _quickSearchOpen,
                                    debugLabel: 'shell.quickSearch',
                                    scrimKey: const Key(
                                      'shell.quickSearch.scrim',
                                    ),
                                    restoreFocusOnClose:
                                        _quickSearchRestoreFocusOnClose,
                                    onDismiss: _closeQuickSearch,
                                    overlay: Builder(
                                      builder: (paletteCtx) {
                                        final isAdmin = paletteCtx
                                            .select<ConnectionBloc?, bool>(
                                              (b) =>
                                                  b?.state.user?.admin == true,
                                            );
                                        final canAddTerminal = paletteCtx
                                            .select<RightDockCubit?, bool>(
                                              (c) =>
                                                  c?.state.canAddTerminalTab ??
                                                  false,
                                            );
                                        return QuickSearchOverlay(
                                          onDismiss: _closeQuickSearch,
                                          commands:
                                              defaultShellQuickSearchCommands(
                                                isMacOs:
                                                    isMacOsShortcutPlatform(
                                                      paletteCtx,
                                                    ),
                                                canCreateTerminal:
                                                    kTerminalNativeSupported &&
                                                    isAdmin &&
                                                    canAddTerminal,
                                              ),
                                          onExecuteCommand: (cmd) =>
                                              _handleExecuteQuickSearchCommand(
                                                toastCtx,
                                                cmd,
                                              ),
                                          onSelectTicket: (t) =>
                                              _handleQuickSearchSelectTicket(
                                                toastCtx,
                                                t,
                                              ),
                                          onSelectPlan: (p) =>
                                              _handleQuickSearchSelectPlan(
                                                toastCtx,
                                                p,
                                              ),
                                          onSelectDeliverable: (d) =>
                                              _handleQuickSearchSelectDeliverable(
                                                toastCtx,
                                                d,
                                              ),
                                          onApplyToWorkSearch: (q) =>
                                              _handleQuickSearchApplyToWork(
                                                toastCtx,
                                                q,
                                              ),
                                        );
                                      },
                                    ),
                                    child: Material(
                                      type: MaterialType.canvas,
                                      color: context.visualTokens.canvas,
                                      child: Column(
                                        children: [
                                          const _ScopedShellBannerHost(),
                                          Expanded(
                                            child: ColoredBox(
                                              color:
                                                  context.visualTokens.canvas,
                                              child: switch (sizeClass) {
                                                WindowSizeClass.expanded ||
                                                WindowSizeClass.medium =>
                                                  _buildDesktopOrMediumLayout(
                                                    toastCtx,
                                                    layout,
                                                    viewport: viewport,
                                                    maxWidth:
                                                        constraints.maxWidth,
                                                  ),
                                                WindowSizeClass.compact =>
                                                  _buildCompactLayout(
                                                    toastCtx,
                                                    layout,
                                                    maxWidth:
                                                        constraints.maxWidth,
                                                  ),
                                              },
                                            ),
                                          ),
                                          if (sizeClass ==
                                              WindowSizeClass.compact)
                                            _CompactBottomNav(
                                              section: layout.section,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildDesktopOrMediumLayout(
    BuildContext context,
    ShellLayoutState layout, {
    required ShellViewportLayout viewport,
    required double maxWidth,
  }) {
    final tokens = context.visualTokens;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final sizeClass = viewport.sizeClass;
    final hasOverlay = viewport.rightDockVisible && viewport.rightDockAsOverlay;

    void closeOverlayDock() {
      final cubit = context.read<ShellLayoutCubit>();
      if (sizeClass == WindowSizeClass.expanded) {
        if (cubit.state.rightInspectorOpen) {
          cubit.toggleRightInspector(sizeClass: WindowSizeClass.expanded);
        }
      } else {
        cubit.closeOverlayInspector();
      }
    }

    return ModalOverlayShell(
      active: hasOverlay,
      debugLabel: 'shell.overlayDock',
      scrimKey: const Key('shell.mediumInspectorScrim'),
      scrimColor: tokens.scrim,
      onDismiss: closeOverlayDock,
      overlayBuilder: (context, wrapFocusTrap) => PositionedDirectional(
        top: 0,
        bottom: 0,
        end: 0,
        child: Builder(
          builder: (context) {
            final activeKind = context
                .select<RightDockCubit?, RightPanelTabKind?>(
                  (c) => c?.state.activeTab?.kind,
                );
            final overlayWidth = sizeClass == WindowSizeClass.medium
                ? (activeKind == null ||
                          activeKind == RightPanelTabKind.context ||
                          activeKind == RightPanelTabKind.plan
                      ? ShellLayoutState.defaultRightInspectorWidth
                      : (maxWidth * 0.88).clamp(360.0, 680.0))
                : viewport.rightDockWidth;
            return wrapFocusTrap(
              SizedBox(
                width: overlayWidth,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.panel,
                    border: BorderDirectional(
                      start: BorderSide(color: tokens.hairline),
                    ),
                  ),
                  child: RightDockPane(
                    sizeClass: sizeClass,
                    isDockVisible: hasOverlay,
                    onInsertFileMention: _insertFileMention,
                    onQuoteFromFile: _quoteFromFile,
                    onSendReviewBatch: (
                      message, {
                      kind = DiffPromptKind.reviewBatch,
                    }) => _sendReviewBatch(context, message, kind: kind),
                    onTerminalFocusChanged: (focused) {
                      if (_terminalFocused != focused && mounted) {
                        setState(() => _terminalFocused = focused);
                      }
                    },
                  ),
                ),
              ),
            );
          },
        ),
      ),
      child: ModalOverlayShell(
        active: viewport.sidebarAsOverlay && !hasOverlay,
        debugLabel: 'shell.mediumSidebarOverlay',
        scrimKey: const Key('shell.mediumSidebarScrim'),
        scrimColor: tokens.scrim,
        fallbackRestoreFocusNode: _foldButtonFocusNode,
        onDismiss: () =>
            context.read<ShellLayoutCubit>().clearSidebarAutoFoldOverride(),
        overlayBuilder: (context, wrapFocusTrap) => PositionedDirectional(
          top: 0,
          bottom: 0,
          start: 0,
          width: ShellLayoutState.mediumLeftSidebarWidth,
          child: wrapFocusTrap(
            DecoratedBox(
              key: const Key('shell.mediumSidebarOverlay'),
              decoration: BoxDecoration(
                color: tokens.canvas,
                border: BorderDirectional(
                  end: BorderSide(color: tokens.hairline),
                ),
              ),
              child: LeftSidebarPane(
                sizeClass: WindowSizeClass.medium,
                metrics: DividedSidebarMetrics.open(
                  expandedWidth: ShellLayoutState.mediumLeftSidebarWidth,
                ),
                foldButtonFocusNode: _foldButtonFocusNode,
                onSelectItem: () => context
                    .read<ShellLayoutCubit>()
                    .clearSidebarAutoFoldOverride(),
                onToggleFold: () => context
                    .read<ShellLayoutCubit>()
                    .toggleLeftSidebar(currentlyVisuallyOpen: true),
              ),
            ),
          ),
        ),
        child: FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: Stack(
            key: sizeClass == WindowSizeClass.expanded
                ? const Key('shell.expandedLayout')
                : const Key('shell.mediumLayout'),
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (viewport.showSidebar && viewport.sidebarAsOverlay)
                    const SizedBox(
                      width: ShellLayoutState.foldedLeftSidebarWidth + 1.0,
                    )
                  else if (viewport.showSidebar)
                    FocusTraversalOrder(
                      order: const NumericFocusOrder(1),
                      child: DividedSidebarSlot(
                        open: viewport.sidebarOpen,
                        expandedWidth: sizeClass == WindowSizeClass.medium
                            ? ShellLayoutState.mediumLeftSidebarWidth
                            : layout.leftSidebarWidth,
                        railWidth: ShellLayoutState.foldedLeftSidebarWidth,
                        onAnimatingChanged: _handleSidebarAnimatingChanged,
                        builder: (ctx, metrics) => LeftSidebarPane(
                          sizeClass: sizeClass,
                          metrics: metrics,
                          foldButtonFocusNode: _foldButtonFocusNode,
                          onToggleFold: () =>
                              ctx.read<ShellLayoutCubit>().toggleLeftSidebar(
                                currentlyVisuallyOpen:
                                    viewport.sidebarOpen ||
                                    viewport.sidebarAsOverlay,
                              ),
                        ),
                      ),
                    ),
                  Expanded(
                    key: const ValueKey<String>('shell.centerStageExpanded'),
                    child: FocusTraversalOrder(
                      order: const NumericFocusOrder(3),
                      child: CenterStagePane(
                        sizeClass: sizeClass,
                        composerController: _composerController,
                        frozenBodyWidth:
                            (_sidebarAnimating || _rightDockAnimating)
                            ? viewport.centerWidth
                            : null,
                        searchFocusNode: _searchFocusNode,
                        mobileDrawerButtonFocusNode:
                            _mobileDrawerButtonFocusNode,
                        mainContentFocusNode: _mainContentFocusNode,
                        onOpenQuickSearch: () => _openQuickSearch(context),
                        onBottomComposerHeightChanged:
                            _handleCenterComposerHeightChanged,
                      ),
                    ),
                  ),
                  if (!viewport.rightDockAsOverlay)
                    FocusTraversalOrder(
                      order: const NumericFocusOrder(5),
                      child: AnimatedRightDockSlot(
                        open: viewport.rightDockVisible,
                        width: viewport.rightDockWidth,
                        wide: layout.rightInspectorWide,
                        onAnimatingChanged: _handleRightDockAnimatingChanged,
                        child: RightDockPane(
                          sizeClass: sizeClass,
                          isDockVisible: viewport.rightDockVisible,
                          onInsertFileMention: _insertFileMention,
                          onQuoteFromFile: _quoteFromFile,
                          onSendReviewBatch: (
                            message, {
                            kind = DiffPromptKind.reviewBatch,
                          }) => _sendReviewBatch(context, message, kind: kind),
                          onTerminalFocusChanged: (focused) {
                            if (_terminalFocused != focused && mounted) {
                              setState(() => _terminalFocused = focused);
                            }
                          },
                        ),
                      ),
                    ),
                ],
              ),
              if (sizeClass == WindowSizeClass.expanded &&
                  !hasOverlay &&
                  viewport.showSidebar &&
                  viewport.sidebarOpen &&
                  !_sidebarAnimating)
                PositionedDirectional(
                  top: AppVisualTokens.headerHeight,
                  bottom: 0,
                  start:
                      viewport.sidebarWidth +
                      0.5 -
                      AppVisualTokens.minTargetSize / 2,
                  width: AppVisualTokens.minTargetSize,
                  child: FocusTraversalOrder(
                    order: const NumericFocusOrder(2),
                    child: _PaneResizeHandle(
                      handleKey: const Key('shell.leftResizeHandle'),
                      menuKeyPrefix: 'shell.leftResizeHandle',
                      semanticLabel: '调整左侧栏宽度',
                      currentWidth: layout.leftSidebarWidth,
                      minWidth: ShellLayoutState.minLeftSidebarWidth,
                      maxWidth: ShellLayoutState.maxLeftSidebarWidth,
                      defaultWidth: ShellLayoutState.defaultLeftSidebarWidth,
                      menuAnchor: AlignmentDirectional.centerStart,
                      childAnchor: AlignmentDirectional.centerEnd,
                      onDragDelta: (dx) {
                        final delta = isRtl ? -dx : dx;
                        final cubit = context.read<ShellLayoutCubit>();
                        cubit.setLeftSidebarWidth(
                          cubit.state.leftSidebarWidth + delta,
                          persist: false,
                        );
                      },
                      onDragEnd: () {
                        context
                            .read<ShellLayoutCubit>()
                            .persistLeftSidebarWidth();
                      },
                      onKeyboardDelta: (dx) {
                        final delta = isRtl ? -dx : dx;
                        final cubit = context.read<ShellLayoutCubit>();
                        cubit.setLeftSidebarWidth(
                          cubit.state.leftSidebarWidth + delta,
                        );
                      },
                      onStepWidth: (delta) {
                        final cubit = context.read<ShellLayoutCubit>();
                        cubit.setLeftSidebarWidth(
                          cubit.state.leftSidebarWidth + delta,
                        );
                      },
                      onResetWidth: () {
                        context.read<ShellLayoutCubit>().setLeftSidebarWidth(
                          ShellLayoutState.defaultLeftSidebarWidth,
                        );
                      },
                    ),
                  ),
                ),
              if (sizeClass == WindowSizeClass.expanded &&
                  !hasOverlay &&
                  viewport.rightDockVisible &&
                  !viewport.rightDockAsOverlay &&
                  !_rightDockAnimating)
                PositionedDirectional(
                  top: AppVisualTokens.headerHeight,
                  bottom: 0,
                  end:
                      viewport.rightDockWidth +
                      0.5 -
                      AppVisualTokens.minTargetSize / 2,
                  width: AppVisualTokens.minTargetSize,
                  child: FocusTraversalOrder(
                    order: const NumericFocusOrder(4),
                    child: _PaneResizeHandle(
                      handleKey: const Key('shell.rightResizeHandle'),
                      menuKeyPrefix: 'shell.rightResizeHandle',
                      semanticLabel: '调整右侧面板宽度',
                      currentWidth: viewport.rightDockWidth,
                      minWidth: ShellLayoutState.minRightInspectorWidth,
                      maxWidth: ShellLayoutState.maxRightInspectorWidth,
                      defaultWidth: ShellLayoutState.defaultRightInspectorWidth,
                      menuAnchor: AlignmentDirectional.centerEnd,
                      childAnchor: AlignmentDirectional.centerStart,
                      onDragDelta: (dx) {
                        final delta = isRtl ? -dx : dx;
                        final cubit = context.read<ShellLayoutCubit>();
                        final current = cubit.state.rightInspectorWide
                            ? viewport.rightDockWidth
                            : cubit.state.rightInspectorWidth;
                        cubit.setRightInspectorWidth(
                          current - delta,
                          persist: false,
                        );
                      },
                      onDragEnd: () {
                        context
                            .read<ShellLayoutCubit>()
                            .persistRightInspectorWidth();
                      },
                      onKeyboardDelta: (dx) {
                        final delta = isRtl ? -dx : dx;
                        final cubit = context.read<ShellLayoutCubit>();
                        final current = cubit.state.rightInspectorWide
                            ? viewport.rightDockWidth
                            : cubit.state.rightInspectorWidth;
                        cubit.setRightInspectorWidth(current - delta);
                      },
                      onStepWidth: (delta) {
                        final cubit = context.read<ShellLayoutCubit>();
                        final current = cubit.state.rightInspectorWide
                            ? viewport.rightDockWidth
                            : cubit.state.rightInspectorWidth;
                        cubit.setRightInspectorWidth(current + delta);
                      },
                      onResetWidth: () {
                        context.read<ShellLayoutCubit>().setRightInspectorWidth(
                          ShellLayoutState.defaultRightInspectorWidth,
                        );
                      },
                    ),
                  ),
                ),
              PositionedDirectional(
                top: 8,
                start: isMacOsDesktopChrome
                    ? AppVisualTokens.macOsTrafficLightsInset + 8
                    : 12,
                child: FocusTraversalOrder(
                  order: const NumericFocusOrder(0),
                  child: _SkipToMainLink(onActivate: _focusMainContent),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCompactLayout(
    BuildContext context,
    ShellLayoutState layout, {
    required double maxWidth,
  }) {
    final tokens = context.visualTokens;
    final hasInspector = layout.overlayInspectorOpen;
    final hasDrawer = layout.mobileDrawerOpen;

    return PopScope(
      canPop: !hasInspector && !hasDrawer,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (hasInspector) {
          context.read<ShellLayoutCubit>().closeOverlayInspector();
        } else if (hasDrawer) {
          _closeMobileDrawerAndRestoreFocus(context);
        }
      },
      child: ModalOverlayShell(
        stackKey: const Key('shell.compactLayout'),
        active: hasInspector,
        debugLabel: 'shell.compactInspector',
        showScrim: false,
        onDismiss: () =>
            context.read<ShellLayoutCubit>().closeOverlayInspector(),
        overlay: DecoratedBox(
          decoration: BoxDecoration(color: tokens.canvas),
          child: RightDockPane(
            sizeClass: WindowSizeClass.compact,
            isDockVisible: hasInspector,
            onInsertFileMention: _insertFileMention,
            onQuoteFromFile: _quoteFromFile,
            onSendReviewBatch: (message, {kind = DiffPromptKind.reviewBatch}) =>
                _sendReviewBatch(context, message, kind: kind),
            onTerminalFocusChanged: (focused) {
              if (_terminalFocused != focused && mounted) {
                setState(() => _terminalFocused = focused);
              }
            },
          ),
        ),
        child: _CompactMobileDrawer(
          open: hasDrawer && !hasInspector,
          restoreFocusOnClose: !hasInspector,
          fallbackRestoreFocusNode: _mobileDrawerButtonFocusNode,
          maxWidth: maxWidth,
          onClose: () => _closeMobileDrawerAndRestoreFocus(context),
          child: CenterStagePane(
            sizeClass: WindowSizeClass.compact,
            composerController: _composerController,
            searchFocusNode: _searchFocusNode,
            mobileDrawerButtonFocusNode: _mobileDrawerButtonFocusNode,
            mainContentFocusNode: _mainContentFocusNode,
            onOpenMobileDrawer: () => _openMobileDrawer(context),
            onOpenQuickSearch: () => _openQuickSearch(context),
            onBottomComposerHeightChanged: _handleCenterComposerHeightChanged,
          ),
        ),
      ),
    );
  }
}

class _CompactMobileDrawer extends StatefulWidget {
  final bool open;
  final bool restoreFocusOnClose;
  final FocusNode? fallbackRestoreFocusNode;
  final double maxWidth;
  final VoidCallback onClose;
  final Widget child;

  const _CompactMobileDrawer({
    required this.open,
    required this.restoreFocusOnClose,
    this.fallbackRestoreFocusNode,
    required this.maxWidth,
    required this.onClose,
    required this.child,
  });

  @override
  State<_CompactMobileDrawer> createState() => _CompactMobileDrawerState();
}

class _CompactMobileDrawerState extends State<_CompactMobileDrawer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _mounted = false;
  bool _reduceMotionActive = false;

  @override
  void initState() {
    super.initState();
    _mounted = widget.open;
    _controller =
        AnimationController(
          vsync: this,
          duration: DividedSidebarSlot.foldDuration,
          value: widget.open ? 1.0 : 0.0,
        )..addStatusListener((status) {
          if (status == AnimationStatus.dismissed && mounted && !widget.open) {
            setState(() => _mounted = false);
          }
        });
  }

  @override
  void didUpdateWidget(covariant _CompactMobileDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open != oldWidget.open) {
      _reduceMotionActive =
          MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      _controller.duration = _reduceMotionActive
          ? DividedSidebarSlot.reducedMotionDuration
          : DividedSidebarSlot.foldDuration;
      if (widget.open) {
        setState(() => _mounted = true);
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final drawerWidth = math.min(widget.maxWidth * 0.84, 360.0);

    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, backgroundChild) {
        final t = _controller.value;
        final curved = _reduceMotionActive
            ? t
            : DividedSidebarSlot.foldCurve.transform(t);
        final scrimColor = Color.lerp(
          Colors.transparent,
          tokens.scrim,
          curved,
        )!;
        final slideDx = _reduceMotionActive
            ? 0.0
            : (isRtl ? 1.0 - curved : -(1.0 - curved));

        return ModalOverlayShell(
          active: widget.open,
          mountOverlayWhenInactive: _mounted,
          debugLabel: 'shell.mobileDrawer',
          scrimKey: const Key('shell.mobileDrawerScrim'),
          scrimColor: scrimColor,
          restoreFocusOnClose: widget.restoreFocusOnClose,
          fallbackRestoreFocusNode: widget.fallbackRestoreFocusNode,
          onDismiss: widget.onClose,
          overlayBuilder: (context, wrapFocusTrap) => PositionedDirectional(
            top: 0,
            bottom: 0,
            start: 0,
            width: drawerWidth,
            child: FractionalTranslation(
              translation: Offset(slideDx, 0.0),
              child: Opacity(
                opacity: _reduceMotionActive ? curved : 1.0,
                child: wrapFocusTrap(
                  DecoratedBox(
                    key: const Key('shell.mobileDrawer'),
                    decoration: BoxDecoration(
                      color: tokens.sidebar,
                      border: BorderDirectional(
                        end: BorderSide(color: tokens.hairline),
                      ),
                    ),
                    child: LeftSidebarPane(
                      sizeClass: WindowSizeClass.compact,
                      onSelectItem: widget.onClose,
                      onToggleFold: widget.onClose,
                    ),
                  ),
                ),
              ),
            ),
          ),
          child: backgroundChild!,
        );
      },
    );
  }
}

class _ShellShortcutsScope extends StatefulWidget {
  final bool terminalFocused;
  final bool rightInspectorOpen;
  final bool quickSearchOpen;
  final WindowSizeClass sizeClass;
  final VoidCallback onFocusSearch;
  final VoidCallback onToggleSidebar;
  final VoidCallback onToggleRightDock;
  final VoidCallback onNewTerminalTab;
  final VoidCallback onFocusComposer;
  final VoidCallback onToggleShortcutsHelp;
  final Widget child;

  const _ShellShortcutsScope({
    required this.terminalFocused,
    required this.rightInspectorOpen,
    required this.quickSearchOpen,
    required this.sizeClass,
    required this.onFocusSearch,
    required this.onToggleSidebar,
    required this.onToggleRightDock,
    required this.onNewTerminalTab,
    required this.onFocusComposer,
    required this.onToggleShortcutsHelp,
    required this.child,
  });

  @override
  State<_ShellShortcutsScope> createState() => _ShellShortcutsScopeState();
}

class _ShellShortcutsScopeState extends State<_ShellShortcutsScope> {
  final FocusNode _shortcutsFocusNode = FocusNode(
    debugLabel: 'shell.shortcuts',
    canRequestFocus: false,
    skipTraversal: true,
  );
  bool _isCurrentRoute = true;
  Map<ShortcutActivator, VoidCallback> _bindings =
      const <ShortcutActivator, VoidCallback>{};

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addLateKeyEventHandler(_handleLateKeyEvent);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isCurrentRoute = ModalRoute.isCurrentOf(context) ?? true;
  }

  @override
  void dispose() {
    FocusManager.instance.removeLateKeyEventHandler(_handleLateKeyEvent);
    _shortcutsFocusNode.dispose();
    super.dispose();
  }

  KeyEventResult _dispatchBindings(KeyEvent event) {
    if (widget.quickSearchOpen) {
      return KeyEventResult.ignored;
    }
    var handled = false;
    for (final entry in _bindings.entries) {
      if (entry.key.accepts(event, HardwareKeyboard.instance)) {
        entry.value();
        handled = true;
      }
    }
    return handled ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  KeyEventResult _handleFocusKeyEvent(FocusNode node, KeyEvent event) {
    return _dispatchBindings(event);
  }

  KeyEventResult _handleLateKeyEvent(KeyEvent event) {
    if (!mounted || _shortcutsFocusNode.hasFocus || !_isCurrentRoute) {
      return KeyEventResult.ignored;
    }
    return _dispatchBindings(event);
  }

  @override
  Widget build(BuildContext context) {
    final isTerminalTab = context.select<RightDockCubit?, bool>(
      (c) => c?.state.activeTab?.kind == RightPanelTabKind.terminal,
    );
    // When a terminal tab is active in the right dock, single-modifier Ctrl+*
    // keystrokes must reach the shell (Ctrl+C/Ctrl+K/etc.), so those bindings
    // are dropped while Cmd and non-conflicting Ctrl+Shift escape chords stay.
    final terminalActive =
        widget.terminalFocused || (widget.rightInspectorOpen && isTerminalTab);
    final cubit = context.read<ShellLayoutCubit>();
    void guardedSelectSection(NavSection target) {
      if (cubit.state.section == target) return;
      unawaited(() async {
        final proceed = await confirmDiscardBeforeGovernanceNavigation(context);
        if (!proceed || !context.mounted) return;
        cubit.selectSection(target);
      }());
    }

    void guardedToggleSettings() {
      unawaited(() async {
        final proceed = await confirmDiscardBeforeGovernanceNavigation(context);
        if (!proceed || !context.mounted) return;
        cubit.toggleSettings();
      }());
    }

    final bindings = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
          widget.onFocusSearch,
      const SingleActivator(
        LogicalKeyboardKey.keyK,
        control: true,
        shift: true,
      ): widget.onFocusSearch,
      const SingleActivator(LogicalKeyboardKey.comma, meta: true):
          guardedToggleSettings,
      const SingleActivator(LogicalKeyboardKey.backslash, meta: true):
          widget.onToggleSidebar,
      const SingleActivator(
        LogicalKeyboardKey.backslash,
        control: true,
        shift: true,
      ): widget.onToggleSidebar,
      const SingleActivator(LogicalKeyboardKey.keyB, meta: true, alt: true):
          widget.onToggleRightDock,
      const SingleActivator(LogicalKeyboardKey.keyB, control: true, alt: true):
          widget.onToggleRightDock,
      const SingleActivator(LogicalKeyboardKey.keyJ, meta: true):
          widget.onNewTerminalTab,
      const SingleActivator(
        LogicalKeyboardKey.keyJ,
        control: true,
        shift: true,
      ): widget.onNewTerminalTab,
      const SingleActivator(LogicalKeyboardKey.keyL, meta: true):
          widget.onFocusComposer,
      const SingleActivator(
        LogicalKeyboardKey.keyL,
        control: true,
        shift: true,
      ): widget.onFocusComposer,
      const SingleActivator(LogicalKeyboardKey.slash, meta: true):
          widget.onToggleShortcutsHelp,
      const SingleActivator(
        LogicalKeyboardKey.slash,
        control: true,
        shift: true,
      ): widget.onToggleShortcutsHelp,
      const SingleActivator(LogicalKeyboardKey.keyN, meta: true, shift: true):
          cubit.toggleExternalIssuesDrawer,
      const SingleActivator(
        LogicalKeyboardKey.keyN,
        control: true,
        shift: true,
      ): cubit.toggleExternalIssuesDrawer,
      for (var i = 0; i < primaryNavSections.length; i++)
        SingleActivator(
          LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
          meta: true,
        ): () =>
            guardedSelectSection(primaryNavSections[i]),
    };
    if (!terminalActive) {
      bindings[const SingleActivator(LogicalKeyboardKey.keyK, control: true)] =
          widget.onFocusSearch;
      bindings[const SingleActivator(LogicalKeyboardKey.comma, control: true)] =
          guardedToggleSettings;
      bindings[const SingleActivator(
            LogicalKeyboardKey.backslash,
            control: true,
          )] =
          widget.onToggleSidebar;
      bindings[const SingleActivator(LogicalKeyboardKey.keyJ, control: true)] =
          widget.onNewTerminalTab;
      bindings[const SingleActivator(LogicalKeyboardKey.keyL, control: true)] =
          widget.onFocusComposer;
      bindings[const SingleActivator(LogicalKeyboardKey.slash, control: true)] =
          widget.onToggleShortcutsHelp;
      for (var i = 0; i < primaryNavSections.length; i++) {
        bindings[SingleActivator(
          LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
          control: true,
        )] = () =>
            guardedSelectSection(primaryNavSections[i]);
      }
    }
    _bindings = bindings;
    return Focus(
      focusNode: _shortcutsFocusNode,
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handleFocusKeyEvent,
      child: widget.child,
    );
  }
}

class _ScopedShellBannerHost extends StatelessWidget {
  const _ScopedShellBannerHost();

  @override
  Widget build(BuildContext context) {
    final isMainSessionSection = context.select(
      (ShellLayoutCubit c) => c.state.section == NavSection.mainSession,
    );
    return BlocBuilder<ConnectionBloc, HubConnectionState>(
      buildWhen: (prev, next) =>
          prev.hubReachable != next.hubReachable ||
          prev.webSocketState != next.webSocketState ||
          prev.phase != next.phase ||
          prev.hubUrl != next.hubUrl ||
          prev.checkingHealth != next.checkingHealth ||
          prev.localHubSupported != next.localHubSupported ||
          prev.isLocalMode != next.isLocalMode ||
          prev.errorMessage != next.errorMessage ||
          prev.isConnected != next.isConnected ||
          prev.isMainSessionDegraded != next.isMainSessionDegraded ||
          prev.degradedReasons != next.degradedReasons ||
          prev.isPaused != next.isPaused ||
          prev.hubStatus?.pauseItem != next.hubStatus?.pauseItem ||
          prev.user?.admin != next.user?.admin,
      builder: (context, conn) => ShellBannerHost(
        conn: conn,
        isMainSessionSection: isMainSessionSection,
      ),
    );
  }
}

class _CompactBottomNav extends StatelessWidget {
  final NavSection section;

  const _CompactBottomNav({required this.section});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final tickets = context.select((TicketBoardCubit c) => c.state.tickets);
    final plansSlice = context.select(
      (PlansBloc b) => (
        plans: b.state.plans,
        deletedPlanIds: b.state.deletedPlanIds,
        pendingHumanQuestionCounts: b.state.pendingHumanQuestionCounts,
      ),
    );
    final conversationItems = context.select(
      (MainSessionBloc b) => b.state.conversationItems,
    );
    final needsPersonCount = computeAttentionSummary(
      tickets: tickets,
      plans: plansSlice.plans,
      conversationItems: conversationItems,
      deletedPlanIds: plansSlice.deletedPlanIds,
      pendingPlanHumanQuestionCounts: plansSlice.pendingHumanQuestionCounts,
    ).totalCount;
    final currentIndex = switch (section) {
      NavSection.workbench => 0,
      NavSection.work => 1,
      NavSection.cron => 2,
      NavSection.decisions => 3,
      NavSection.observability => 4,
      _ when section.isSettings => 4,
      _ => 4,
    };
    return Semantics(
      role: SemanticsRole.navigation,
      container: true,
      explicitChildNodes: true,
      label: '底部导航',
      child: SaBottomNavBar(
        key: const Key('shell.bottomNavigationBar'),
        index: currentIndex,
        onChange: (idx) {
          if (idx == 4) {
            context.read<ShellLayoutCubit>().openMobileDrawer();
            return;
          }
          if (idx == currentIndex) return;
          unawaited(() async {
            final proceed = await confirmDiscardBeforeGovernanceNavigation(
              context,
            );
            if (!proceed || !context.mounted) return;
            final cubit = context.read<ShellLayoutCubit>();
            switch (idx) {
              case 0:
                cubit.selectSection(NavSection.workbench);
              case 1:
                cubit.openWork();
              case 2:
                cubit.selectSection(NavSection.cron);
              case 3:
                cubit.selectSection(NavSection.decisions);
            }
          }());
        },
        items: [
          SaBottomNavItem(
            icon: Stack(
              clipBehavior: Clip.none,
              children: [
                const Icon(LucideIcons.bot),
                if (needsPersonCount > 0)
                  Positioned(
                    right: -6,
                    top: -4,
                    child: Container(
                      key: const Key('shell.nav.workbenchBadge'),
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
                      constraints: const BoxConstraints(minWidth: 14),
                      child: Text(
                        needsPersonCount > 99 ? '99+' : '$needsPersonCount',
                        style: TextStyle(
                          color: tokens.dangerBadgeFg,
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          height: 1.1,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
              ],
            ),
            label: Text(NavSection.workbench.label),
          ),
          SaBottomNavItem(
            icon: const Icon(LucideIcons.kanban),
            label: Text(NavSection.work.label),
          ),
          SaBottomNavItem(
            icon: const Icon(LucideIcons.clock),
            label: Text(NavSection.cron.label),
          ),
          SaBottomNavItem(
            icon: const Icon(LucideIcons.brain),
            label: Text(NavSection.decisions.label),
          ),
          const SaBottomNavItem(
            icon: Icon(LucideIcons.ellipsis),
            label: Text('更多'),
          ),
        ],
      ),
    );
  }
}

class _ShellDocumentTitle extends StatelessWidget {
  final ShellLayoutState layout;
  final Widget child;

  const _ShellDocumentTitle({required this.layout, required this.child});

  @override
  Widget build(BuildContext context) {
    final activePlanTitle = context.select<PlansBloc?, String?>((bloc) {
      if (layout.section != NavSection.plans) {
        return null;
      }
      final state = bloc?.state;
      final selectedId = state?.selectedPlanId;
      if (selectedId == null) return null;
      final detailTitle = state?.detail?.title.trim();
      if (detailTitle != null && detailTitle.isNotEmpty) {
        return detailTitle;
      }
      for (final p in state?.plans ?? const <PlanSummary>[]) {
        if (p.id == selectedId) {
          final t = p.title.trim();
          if (t.isNotEmpty) return t;
        }
      }
      return null;
    });
    final ticketContext = context
        .select<TicketDetailBloc?, ({String? label, String? title})>((bloc) {
          if (layout.section != NavSection.work) {
            return (label: null, title: null);
          }
          final state = bloc?.state;
          final openId = state?.openTicketId;
          if (openId == null || openId.trim().isEmpty) {
            return (label: null, title: null);
          }
          final ticket = state?.ticket;
          final label = ticket?.shortName.trim();
          final title = ticket?.title.trim();
          return (
            label: label != null && label.isNotEmpty ? label : openId.trim(),
            title: title != null && title.isNotEmpty ? title : null,
          );
        });
    final pageTitle = buildShellDocumentTitle(
      section: layout.section,
      boardViewMode: layout.boardViewMode,
      activePlanTitle: activePlanTitle,
      openTicketLabel: ticketContext.label,
      openTicketTitle: ticketContext.title,
    );
    return Title(
      title: pageTitle,
      color: context.visualTokens.actionBg,
      child: child,
    );
  }
}

/// Focus-visible skip-to-main control (WCAG 2.2 SC 2.4.1) placed ahead of
/// `LeftSidebarPane` in focus traversal order. Stays visually hidden and
/// ignores pointer hits when unfocused so it never obstructs macOS window
/// drag areas or header controls.
class _SkipToMainLink extends StatefulWidget {
  final VoidCallback onActivate;

  const _SkipToMainLink({required this.onActivate});

  @override
  State<_SkipToMainLink> createState() => _SkipToMainLinkState();
}

class _SkipToMainLinkState extends State<_SkipToMainLink> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return IgnorePointer(
      ignoring: !_focused,
      child: Semantics(
        button: true,
        label: '跳至主内容',
        child: FocusableActionDetector(
          key: const Key('shell.skipToMainLink'),
          onFocusChange: (focused) {
            if (_focused != focused && mounted) {
              setState(() => _focused = focused);
            }
          },
          actions: <Type, Action<Intent>>{
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                widget.onActivate();
                return null;
              },
            ),
            ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
              onInvoke: (_) {
                widget.onActivate();
                return null;
              },
            ),
          },
          child: GestureDetector(
            onTap: widget.onActivate,
            child: Opacity(
              opacity: _focused ? 1.0 : 0.0,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: theme.colors.primary,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                  border: Border.all(color: tokens.borderFocus, width: 2),
                  boxShadow: tokens.floatingShadow,
                ),
                child: Text(
                  '跳至主内容',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.primaryForeground,
                    fontWeight: FontWeight.w600,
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

class _ResizePaneIntent extends Intent {
  final double dx;

  const _ResizePaneIntent(this.dx);
}

class _PaneResizeHandle extends StatefulWidget {
  static const double _kArrowStep = 24.0;
  static const double _kShiftArrowStep = 48.0;

  final Key handleKey;
  final String menuKeyPrefix;
  final String semanticLabel;
  final double currentWidth;
  final double minWidth;
  final double maxWidth;
  final double defaultWidth;
  final AlignmentGeometry menuAnchor;
  final AlignmentGeometry childAnchor;
  final ValueChanged<double> onDragDelta;
  final VoidCallback onDragEnd;
  final ValueChanged<double> onKeyboardDelta;
  final ValueChanged<double> onStepWidth;
  final VoidCallback onResetWidth;

  const _PaneResizeHandle({
    required this.handleKey,
    required this.menuKeyPrefix,
    required this.semanticLabel,
    required this.currentWidth,
    required this.minWidth,
    required this.maxWidth,
    required this.defaultWidth,
    required this.menuAnchor,
    required this.childAnchor,
    required this.onDragDelta,
    required this.onDragEnd,
    required this.onKeyboardDelta,
    required this.onStepWidth,
    required this.onResetWidth,
  });

  @override
  State<_PaneResizeHandle> createState() => _PaneResizeHandleState();
}

class _PaneResizeHandleState extends State<_PaneResizeHandle> {
  late final FocusNode _focusNode;
  bool _hovered = false;
  bool _focused = false;
  bool _dragging = false;
  bool _dragUpdated = false;
  final SaPopoverController _menuController = SaPopoverController();

  void _finishDrag() {
    final shouldCommit = _dragging && _dragUpdated;
    if (_dragging) {
      setState(() => _dragging = false);
    }
    _dragUpdated = false;
    if (shouldCommit) {
      widget.onDragEnd();
    }
  }

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(debugLabel: widget.menuKeyPrefix);
  }

  @override
  void dispose() {
    _menuController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = _hovered || _dragging || _focused;
    final tokens = context.visualTokens;
    final indicatorColor = _focused
        ? tokens.borderFocus
        : _dragging
        ? Color.lerp(tokens.borderSubtle, tokens.borderFocus, 0.35)!
        : _hovered
        ? tokens.borderSubtle
        : Colors.transparent;
    final step = _PaneResizeHandle._kArrowStep;
    final shiftStep = _PaneResizeHandle._kShiftArrowStep;
    final canNarrow = widget.currentWidth > widget.minWidth + 0.5;
    final canWiden = widget.currentWidth < widget.maxWidth - 0.5;
    final canReset = (widget.currentWidth - widget.defaultWidth).abs() >= 0.5;
    final increasedWidth = (widget.currentWidth + step).clamp(
      widget.minWidth,
      widget.maxWidth,
    );
    final decreasedWidth = (widget.currentWidth - step).clamp(
      widget.minWidth,
      widget.maxWidth,
    );

    return AccessiblePopoverMenu(
      controller: _menuController,
      childFocusNode: _focusNode,
      alignEnd:
          widget.menuAnchor == Alignment.topRight ||
          widget.menuAnchor == Alignment.bottomRight,
      popupGap: 6,
      entriesBuilder: (_) => <SaMenuEntry>[
        SaMenuItem(
          key: Key('${widget.menuKeyPrefix}.narrower'),
          enabled: canNarrow,
          icon: const Icon(LucideIcons.minus, size: 14),
          label: '收窄 (-${step.round()}px)',
          onSelected: () => widget.onStepWidth(-step),
        ),
        SaMenuItem(
          key: Key('${widget.menuKeyPrefix}.wider'),
          enabled: canWiden,
          icon: const Icon(LucideIcons.plus, size: 14),
          label: '加宽 (+${step.round()}px)',
          onSelected: () => widget.onStepWidth(step),
        ),
        SaMenuItem(
          key: Key('${widget.menuKeyPrefix}.reset'),
          enabled: canReset,
          icon: const Icon(LucideIcons.rotateCcw, size: 14),
          label: '恢复默认 (${widget.defaultWidth.round()}px)',
          onSelected: widget.onResetWidth,
        ),
      ],
      triggerBuilder: (context, expanded, triggerFocusNode, toggle) => Semantics(
        key: widget.handleKey,
        container: true,
        slider: true,
        expanded: expanded,
        label: widget.semanticLabel,
        value: '${widget.currentWidth.round()}px',
        increasedValue: '${increasedWidth.round()}px',
        decreasedValue: '${decreasedWidth.round()}px',
        onIncrease: () => widget.onStepWidth(step),
        onDecrease: () => widget.onStepWidth(-step),
        child: FocusableActionDetector(
          focusNode: triggerFocusNode,
          mouseCursor: SystemMouseCursors.resizeColumn,
          onShowHoverHighlight: (v) {
            if (_hovered != v && mounted) setState(() => _hovered = v);
          },
          onShowFocusHighlight: (v) {
            if (_focused != v && mounted) setState(() => _focused = v);
          },
          shortcuts: <ShortcutActivator, Intent>{
            SingleActivator(LogicalKeyboardKey.arrowLeft): _ResizePaneIntent(
              -step,
            ),
            SingleActivator(LogicalKeyboardKey.arrowRight): _ResizePaneIntent(
              step,
            ),
            SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true):
                _ResizePaneIntent(-shiftStep),
            SingleActivator(LogicalKeyboardKey.arrowRight, shift: true):
                _ResizePaneIntent(shiftStep),
          },
          actions: <Type, Action<Intent>>{
            _ResizePaneIntent: CallbackAction<_ResizePaneIntent>(
              onInvoke: (intent) {
                widget.onKeyboardDelta(intent.dx);
                return null;
              },
            ),
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                toggle();
                return null;
              },
            ),
            ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
              onInvoke: (_) {
                toggle();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: toggle,
            onHorizontalDragStart: (_) {
              _menuController.hide();
              _dragUpdated = false;
              setState(() => _dragging = true);
            },
            onHorizontalDragUpdate: (d) {
              _dragUpdated = true;
              widget.onDragDelta(d.delta.dx);
            },
            onHorizontalDragEnd: (_) => _finishDrag(),
            onHorizontalDragCancel: _finishDrag,
            // The enclosing Positioned already fixes the 24px pointer target
            // width; loosen constraints via Center so the visual hairline does
            // not stretch to the full 24px hit strip.
            child: Center(
              child: AnimatedContainer(
                key: Key('${widget.menuKeyPrefix}.indicator'),
                duration: const Duration(milliseconds: 120),
                width: _focused ? 3 : (active ? 2 : 0),
                height: double.infinity,
                decoration: BoxDecoration(
                  color: indicatorColor,
                  borderRadius: _focused
                      ? BorderRadius.circular(AppVisualTokens.radiusMicro)
                      : BorderRadius.zero,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Keeps the unified [RightDockCubit] contextual tabs (`plan` and `ticket`) in
/// sync with active navigation, selected plan, and open ticket state.
class _RightDockContextSync extends StatefulWidget {
  final WindowSizeClass sizeClass;
  final Widget child;

  const _RightDockContextSync({required this.sizeClass, required this.child});

  @override
  State<_RightDockContextSync> createState() => _RightDockContextSyncState();
}

class _RightDockContextSyncState extends State<_RightDockContextSync> {
  int? _lastSyncedPlanId;
  String? _lastSyncedTicketId;
  bool _hadTicketTab = false;

  int? _computeActivePlanId(BuildContext context) {
    final layout = context.read<ShellLayoutCubit?>()?.state;
    if (layout?.section != NavSection.plans) {
      return null;
    }
    final plans = context.read<PlansBloc?>()?.state;
    if (plans?.selectedPlanId == null || plans?.detail == null) return null;
    return plans!.detail!.id;
  }

  void _syncPlan({bool allowAutoOpen = true}) {
    if (!mounted) return;
    final dockCubit = context.read<RightDockCubit?>();
    if (dockCubit == null) return;
    final nextPlanId = _computeActivePlanId(context);
    if (nextPlanId == _lastSyncedPlanId) return;
    final prevPlanId = _lastSyncedPlanId;
    _lastSyncedPlanId = nextPlanId;
    dockCubit.syncPlanContext(planId: nextPlanId);
    if (allowAutoOpen &&
        nextPlanId != null &&
        prevPlanId != nextPlanId &&
        widget.sizeClass == WindowSizeClass.expanded) {
      final layoutCubit = context.read<ShellLayoutCubit?>();
      if (layoutCubit != null && !layoutCubit.state.rightInspectorOpen) {
        layoutCubit.openInspector(sizeClass: widget.sizeClass);
      }
    }
  }

  void _syncTicket() {
    if (!mounted) return;
    final dockCubit = context.read<RightDockCubit?>();
    final detailBloc = context.read<TicketDetailBloc?>();
    if (dockCubit == null || detailBloc == null) return;
    final nextTicketId = detailBloc.state.openTicketId;
    if (nextTicketId == _lastSyncedTicketId) return;
    _lastSyncedTicketId = nextTicketId;
    if (nextTicketId == null) {
      dockCubit.closeTicketTab();
      return;
    }
    dockCubit.openTicketTab(nextTicketId, activate: true);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _hadTicketTab =
          context.read<RightDockCubit?>()?.state.tabById(
            RightPanelTab.ticketIdConst,
          ) !=
          null;
      _syncPlan(allowAutoOpen: false);
      _syncTicket();
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasPlans = context.read<PlansBloc?>() != null;
    final hasDetail = context.read<TicketDetailBloc?>() != null;
    final hasDock = context.read<RightDockCubit?>() != null;
    final hasLayout = context.read<ShellLayoutCubit?>() != null;

    Widget current = widget.child;
    if (hasDock && hasDetail) {
      current = BlocListener<RightDockCubit, RightDockState>(
        listenWhen: (prev, next) {
          final prevHas = prev.tabById(RightPanelTab.ticketIdConst) != null;
          final nextHas = next.tabById(RightPanelTab.ticketIdConst) != null;
          return prevHas != nextHas;
        },
        listener: (ctx, dock) {
          final nextHas = dock.tabById(RightPanelTab.ticketIdConst) != null;
          final closedByUser = _hadTicketTab && !nextHas;
          _hadTicketTab = nextHas;
          if (closedByUser) {
            final detailBloc = ctx.read<TicketDetailBloc>();
            if (detailBloc.state.openTicketId != null) {
              detailBloc.add(const TicketPanelClosed());
            }
            if (widget.sizeClass == WindowSizeClass.compact && dock.isEmpty) {
              ctx.read<ShellLayoutCubit?>()?.closeOverlayInspector();
            }
          }
        },
        child: current,
      );
    }
    if (hasDetail && hasDock) {
      current = BlocListener<TicketDetailBloc, TicketDetailState>(
        listenWhen: (prev, next) => prev.openTicketId != next.openTicketId,
        listener: (_, _) => _syncTicket(),
        child: current,
      );
    }
    if (hasPlans && hasDock) {
      current = BlocListener<PlansBloc, PlansState>(
        listenWhen: (prev, next) =>
            prev.selectedPlanId != next.selectedPlanId ||
            prev.detail?.id != next.detail?.id,
        listener: (_, _) => _syncPlan(),
        child: current,
      );
    }
    if (hasLayout && hasDock) {
      current = BlocListener<ShellLayoutCubit, ShellLayoutState>(
        listenWhen: (prev, next) =>
            prev.section != next.section ||
            prev.boardViewMode != next.boardViewMode,
        listener: (_, _) => _syncPlan(),
        child: current,
      );
    }
    return current;
  }
}
