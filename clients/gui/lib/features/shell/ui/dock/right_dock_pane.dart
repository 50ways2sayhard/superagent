import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/platform/directory_picker.dart';
import '../../../../core/platform/macos_window_chrome.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../plans/ui/plan_execution_drawer.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../../tickets/state/ticket_detail_bloc.dart';
import '../../../tickets/ui/inspector/ticket_inspector_pane.dart';
import '../../../tickets/ui/shared/ticket_actions.dart';
import '../../state/right_dock_cubit.dart';
import '../../state/shell_layout_cubit.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../file_browser/ui/file_browser_tab.dart';
import '../../../git_diff/state/review_comment.dart';
import '../../../git_diff/ui/git_diff_tab.dart';
import '../../../preview/ui/preview_tab.dart';
import '../../../terminal/ui/terminal_tab.dart';
import '../../../terminal/adapter/terminal_adapter.dart';
import 'active_context_dock_tab.dart';

/// Unified single Right Dock multi-tab container: a 52px tab bar (contextual
/// `计划产出与任务` / `工单详情` plus on-demand `当前上下文`, files, diff, and
/// terminal tabs) above a state-preserving `IndexedStack`, or a clean launcher
/// menu when no tabs are open.
class RightDockPane extends StatelessWidget {
  final WindowSizeClass sizeClass;
  final void Function(String path, {String? projectName})? onInsertFileMention;
  final void Function(
    String selectedText, {
    required String filePath,
    String? projectName,
  })?
  onQuoteFromFile;
  final bool Function(String message, {DiffPromptKind kind})? onSendReviewBatch;
  final void Function(bool focused)? onTerminalFocusChanged;

  const RightDockPane({
    super.key,
    required this.sizeClass,
    this.onInsertFileMention,
    this.onQuoteFromFile,
    this.onSendReviewBatch,
    this.onTerminalFocusChanged,
  });

  @override
  Widget build(BuildContext context) {
    final dock =
        context.watch<RightDockCubit?>()?.state ?? RightDockState.initial();
    final labels = resolveRightPanelTabLabels(dock.tabs);
    return Semantics(
      role: SemanticsRole.complementary,
      container: true,
      explicitChildNodes: true,
      label: '右侧工具面板',
      child: Column(
        key: const Key('shell.rightInspector'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            key: const Key('shell.rightDock.tabBar'),
            constraints: const BoxConstraints(
              minHeight: AppVisualTokens.headerHeight,
            ),
            decoration: BoxDecoration(
              color: context.visualTokens.panel,
              border: Border(
                bottom: BorderSide(color: context.visualTokens.hairline),
              ),
            ),
            child: MacOsWindowDragArea(
              child: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        12,
                        0,
                        4,
                        0,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final tab in dock.tabs)
                            Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: _DockTabChip(
                                key: ValueKey('chip-${tab.id}'),
                                tab: tab,
                                label:
                                    labels[tab.id] ??
                                    (
                                      title: tab.kind.label,
                                      tooltip: tab.kind.label,
                                    ),
                                active: tab.id == dock.activeTabId,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  _AddTabButton(dock: dock),
                  if (sizeClass == WindowSizeClass.expanded)
                    BlocSelector<ShellLayoutCubit, ShellLayoutState, bool>(
                      selector: (s) => s.rightInspectorWide,
                      builder: (context, rightInspectorWide) => AppIconButton(
                        key: const Key('shell.rightDock.wideToggleButton'),
                        semanticLabel: rightInspectorWide ? '还原面板宽度' : '加宽面板',
                        variant: FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        onPress: () => context
                            .read<ShellLayoutCubit>()
                            .toggleRightInspectorWide(),
                        child: Icon(
                          rightInspectorWide
                              ? FLucideIcons.minimize2
                              : FLucideIcons.maximize2,
                          size: 14,
                        ),
                      ),
                    ),
                  AppIconButton(
                    key: const Key('shell.closeRightInspectorButton'),
                    semanticLabel: '收起右侧面板',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: () => context
                        .read<ShellLayoutCubit>()
                        .toggleRightInspector(sizeClass: sizeClass),
                    child: const Icon(FLucideIcons.x, size: 14),
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          ),
          Expanded(
            child: dock.isEmpty
                ? _EmptyDockLauncher(dock: dock)
                : IndexedStack(
                    index: dock.activeIndex,
                    children: [
                      for (final tab in dock.tabs)
                        KeyedSubtree(
                          key: ValueKey(tab.id),
                          child: switch (tab.kind) {
                            RightPanelTabKind.plan => const _PlanDockTab(),
                            RightPanelTabKind.ticket => _TicketDockTab(
                              isActive: tab.id == dock.activeTabId,
                            ),
                            RightPanelTabKind.context =>
                              const ActiveContextDockTab(),
                            RightPanelTabKind.files => Builder(
                              builder: (ctx) {
                                final font = ctx.select(
                                  (ShellLayoutCubit c) => (
                                    monoFontFamily: c.state.monoFontFamily,
                                    monoFontSize: c.state.monoFontSize,
                                  ),
                                );
                                final connSlice = ctx.select(
                                  (ConnectionBloc b) => (
                                    isAdmin: b.state.user?.admin == true,
                                    isLoopbackHub:
                                        NativeDirectoryPicker.isLoopbackHubUrl(
                                          b.state.hubUrl,
                                        ),
                                  ),
                                );
                                final projects = ctx.select(
                                  (GovernanceBloc b) => b.state.projects,
                                );
                                return FileBrowserTab(
                                  key: ValueKey('files-${tab.id}'),
                                  tab: tab,
                                  monoFontFamily: font.monoFontFamily,
                                  monoFontSize: font.monoFontSize,
                                  isAdmin: connSlice.isAdmin,
                                  isLoopbackHub: connSlice.isLoopbackHub,
                                  projects: projects,
                                  onInsertFileMention: onInsertFileMention,
                                  onQuoteFromFile: onQuoteFromFile,
                                  onOpenTerminalAtPath: (cwd, projectName) =>
                                      ctx
                                          .read<RightDockCubit>()
                                          .openTerminalTab(
                                            cwd: cwd,
                                            projectName: projectName,
                                          ),
                                );
                              },
                            ),
                            RightPanelTabKind.diff => Builder(
                              builder: (ctx) {
                                final font = ctx.select(
                                  (ShellLayoutCubit c) => (
                                    monoFontFamily: c.state.monoFontFamily,
                                    monoFontSize: c.state.monoFontSize,
                                  ),
                                );
                                final projects = ctx.select(
                                  (GovernanceBloc b) => b.state.projects,
                                );
                                return GitDiffTab(
                                  key: ValueKey('diff-${tab.id}'),
                                  tab: tab,
                                  monoFontFamily: font.monoFontFamily,
                                  monoFontSize: font.monoFontSize,
                                  projects: projects,
                                  onQuoteFromFile: onQuoteFromFile,
                                  onSendReviewBatch: onSendReviewBatch,
                                );
                              },
                            ),
                            RightPanelTabKind.terminal =>
                              BlocSelector<
                                ShellLayoutCubit,
                                ShellLayoutState,
                                ({String? monoFontFamily, double monoFontSize})
                              >(
                                selector: (s) => (
                                  monoFontFamily: s.monoFontFamily,
                                  monoFontSize: s.monoFontSize,
                                ),
                                builder: (ctx, font) => TerminalTab(
                                  tabId: tab.id,
                                  cwd: tab.rootPath,
                                  projectName: tab.projectName,
                                  pendingCommand: tab.pendingCommand,
                                  pendingCommandSeq: tab.pendingCommandSeq,
                                  monoFontFamily: font.monoFontFamily,
                                  monoFontSize: font.monoFontSize,
                                  onTitleChanged: (title) => ctx
                                      .read<RightDockCubit?>()
                                      ?.updateTab(tab.id, oscTitle: title),
                                  onFocusChanged: onTerminalFocusChanged,
                                ),
                              ),
                            RightPanelTabKind.preview =>
                              BlocSelector<
                                ShellLayoutCubit,
                                ShellLayoutState,
                                ({String? monoFontFamily, double monoFontSize})
                              >(
                                selector: (s) => (
                                  monoFontFamily: s.monoFontFamily,
                                  monoFontSize: s.monoFontSize,
                                ),
                                builder: (ctx, font) => PreviewTab(
                                  key: ValueKey('preview-${tab.id}'),
                                  tabId: tab.id,
                                  isActive: tab.id == dock.activeTabId,
                                  rootPath: tab.rootPath,
                                  projectName: tab.projectName,
                                  initialUrl: tab.previewUrl,
                                  openSeq: tab.openSeq,
                                  monoFontFamily: font.monoFontFamily,
                                  monoFontSize: font.monoFontSize,
                                  onOpenFile: (path, {projectName}) => ctx
                                      .read<RightDockCubit>()
                                      .openFilePreview(
                                        path: path,
                                        projectName: projectName,
                                        rootPath: tab.rootPath,
                                      ),
                                ),
                              ),
                          },
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _DockTabChip extends StatefulWidget {
  final RightPanelTab tab;
  final ({String title, String tooltip}) label;
  final bool active;

  const _DockTabChip({
    super.key,
    required this.tab,
    required this.label,
    required this.active,
  });

  @override
  State<_DockTabChip> createState() => _DockTabChipState();
}

class _DockTabChipState extends State<_DockTabChip> {
  RightPanelTab get tab => widget.tab;
  ({String title, String tooltip}) get label => widget.label;
  bool get active => widget.active;

  @override
  void initState() {
    super.initState();
    if (widget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  @override
  void didUpdateWidget(covariant _DockTabChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  void _reveal() {
    if (!mounted) return;
    Scrollable.ensureVisible(
      context,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      duration: Duration.zero,
    );
  }

  IconData get _icon => switch (tab.kind) {
    RightPanelTabKind.plan => FLucideIcons.listTodo,
    RightPanelTabKind.ticket => FLucideIcons.ticket,
    RightPanelTabKind.context => FLucideIcons.layers,
    RightPanelTabKind.files => FLucideIcons.folderTree,
    RightPanelTabKind.diff => FLucideIcons.fileDiff,
    RightPanelTabKind.terminal => FLucideIcons.terminal,
    RightPanelTabKind.preview => FLucideIcons.globe,
  };

  Future<void> _renameTerminal(BuildContext context) async {
    final cubit = context.read<RightDockCubit>();
    final saved = await showFDialog<String>(
      context: context,
      builder: (dialogCtx, style, animation) => _RenameTerminalDialog(
        initialTitle: tab.customTitle ?? '',
        style: style,
        animation: animation,
      ),
    );
    if (saved != null) {
      cubit.renameTab(tab.id, saved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final cubit = context.read<RightDockCubit>();
    final isTerminal = tab.kind == RightPanelTabKind.terminal;
    final chipKey = switch (tab.kind) {
      RightPanelTabKind.plan => const Key('shell.rightDock.tab.plan'),
      RightPanelTabKind.ticket => const Key('shell.rightDock.tab.ticket'),
      RightPanelTabKind.context => const Key('shell.rightDock.tab.context'),
      _ => Key('shell.rightDock.tab.${tab.id}'),
    };
    Widget chip = FocusableInteractiveControl(
      key: chipKey,
      button: true,
      selected: active,
      excludeSemantics: false,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      onTap: () => cubit.selectTab(tab.id),
      builder: (context, hovered, _) => Container(
        constraints: const BoxConstraints(minHeight: 32),
        padding: EdgeInsets.fromLTRB(9, 6, tab.pinned ? 9 : 4, 6),
        decoration: BoxDecoration(
          color: active
              ? context.visualTokens.active
              : hovered
              ? context.visualTokens.hover
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onDoubleTap: isTerminal ? () => _renameTerminal(context) : null,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _icon,
                    size: 13,
                    color: active
                        ? context.visualTokens.textPrimary
                        : context.visualTokens.textSecondary,
                  ),
                  const SizedBox(width: 5),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 132),
                    child: Text(
                      label.title,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                        color: active
                            ? context.visualTokens.textPrimary
                            : context.visualTokens.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            if (isTerminal)
              _TabRenameButton(
                tabId: tab.id,
                onPress: () => _renameTerminal(context),
              ),
            if (!tab.pinned) _TabCloseButton(tabId: tab.id),
          ],
        ),
      ),
    );
    if (isTerminal) {
      chip = CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.f2): () =>
              _renameTerminal(context),
        },
        child: chip,
      );
    }
    return AppTooltip(
      message: label.tooltip,
      excludeFromSemantics: true,
      child: Listener(
        onPointerDown: (event) {
          if (!tab.pinned && event.buttons == kMiddleMouseButton) {
            cubit.closeTab(tab.id);
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: chip,
        ),
      ),
    );
  }
}

class _TabRenameButton extends StatelessWidget {
  final String tabId;
  final VoidCallback onPress;

  const _TabRenameButton({required this.tabId, required this.onPress});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return SizedBox(
      width: AppVisualTokens.minTargetSize,
      height: AppVisualTokens.minTargetSize,
      child: AppIconButton.compact(
        key: Key('shell.rightDock.rename.$tabId'),
        semanticLabel: '重命名终端标签',
        tooltip: '重命名终端标签 (F2)',
        onPress: onPress,
        padding: const EdgeInsets.all(4),
        child: Icon(
          FLucideIcons.pencil,
          size: 11,
          color: theme.colors.mutedForeground,
        ),
      ),
    );
  }
}

class _TabCloseButton extends StatelessWidget {
  final String tabId;

  const _TabCloseButton({required this.tabId});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return SizedBox(
      width: AppVisualTokens.minTargetSize,
      height: AppVisualTokens.minTargetSize,
      child: AppIconButton(
        key: Key('shell.rightDock.close.$tabId'),
        semanticLabel: '关闭标签页',
        variant: FButtonVariant.ghost,
        size: FButtonSizeVariant.xs,
        onPress: () => context.read<RightDockCubit>().closeTab(tabId),
        child: Icon(
          FLucideIcons.x,
          size: 11,
          color: theme.colors.mutedForeground,
        ),
      ),
    );
  }
}

class _PlanDockTab extends StatelessWidget {
  const _PlanDockTab();

  Future<void> _startBacklogTicket(
    BuildContext context,
    PlanDetailView plan,
    TicketSummary ticket,
  ) async {
    final connBloc = context.read<ConnectionBloc>();
    final boardCubit = context.read<TicketBoardCubit>();
    final plansBloc = context.read<PlansBloc>();
    final toast = ActionToastScope.maybeOf(context);
    if (!connBloc.state.isConnected) return;
    try {
      await boardCubit.startBacklogTicket(ticket.id);
      plansBloc.add(PlanSelected(plan.id));
      toast?.showInfo('已启动任务「${ticket.displayTitle}」');
    } catch (e) {
      toast?.showError(formatHubError(e, fallbackPrefix: '启动任务失败'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = context.select<PlansBloc?, PlanDetailView?>(
      (b) => b?.state.detail,
    );
    if (plan == null) {
      return Center(
        child: Text(
          '暂无选中的计划',
          style: context.theme.typography.body.sm.copyWith(
            color: context.visualTokens.textTertiary,
          ),
        ),
      );
    }
    return PlanExecutionDrawer(
      plan: plan,
      embeddedInDock: true,
      onOpenTicket: (ticketId) => openTicketInRightPanel(context, ticketId),
      onStartBacklogTicket: (ticket) =>
          _startBacklogTicket(context, plan, ticket),
    );
  }
}

class _TicketDockTab extends StatelessWidget {
  final bool isActive;

  const _TicketDockTab({this.isActive = true});

  @override
  Widget build(BuildContext context) {
    final layoutSlice = context.select(
      (ShellLayoutCubit c) => (
        inspectorTab: c.state.inspectorTab,
        monoFontFamily: c.state.monoFontFamily,
        monoFontSize: c.state.monoFontSize,
      ),
    );
    final govSlice = context.select(
      (GovernanceBloc b) => (
        projects: b.state.projects,
        roles: b.state.roles,
        skills: b.state.skills,
        profiles: b.state.profiles,
        watches: b.state.watches,
        wakeups: b.state.wakeups,
        cancellingWatchKeys: b.state.cancellingWatchKeys,
      ),
    );
    final detailSlice = context.select(
      (TicketDetailBloc b) => (
        openTicketId: b.state.openTicketId,
        ticket: b.state.ticket,
        messages: b.state.messages,
        inputs: b.state.inputs,
        activity: b.state.activity,
        trace: b.state.trace,
        runDetails: b.state.runDetails,
        loadingRunIds: b.state.loadingRunIds,
        runStreams: b.state.runStreams,
        deliverables: b.state.deliverables,
        why: b.state.why,
        isLoading: b.state.isLoading,
        stopping: b.state.stopping,
        retrying: b.state.retrying,
        checkpoints: b.state.checkpoints,
        checkpointsIsGitWorkspace: b.state.checkpointsIsGitWorkspace,
        rewinding: b.state.rewinding,
        branching: b.state.branching,
        todos: b.state.todos,
        todosLoaded: b.state.todosLoaded,
        todosMutating: b.state.todosMutating,
        todosError: b.state.todosError,
        submittedFeedbackLabels: b.state.submittedFeedbackLabels,
      ),
    );
    final isAdmin = context.select(
      (ConnectionBloc b) => b.state.user?.admin == true,
    );
    if (detailSlice.openTicketId == null && detailSlice.ticket == null) {
      return Center(
        child: Text(
          '请选择一个工单查看详情',
          style: context.theme.typography.body.sm.copyWith(
            color: context.visualTokens.textTertiary,
          ),
        ),
      );
    }
    final gov = GovernanceState(
      projects: govSlice.projects,
      roles: govSlice.roles,
      skills: govSlice.skills,
      profiles: govSlice.profiles,
      watches: govSlice.watches,
      wakeups: govSlice.wakeups,
      cancellingWatchKeys: govSlice.cancellingWatchKeys,
    );
    final detail = TicketDetailState(
      openTicketId: detailSlice.openTicketId,
      ticket: detailSlice.ticket,
      messages: detailSlice.messages,
      inputs: detailSlice.inputs,
      activity: detailSlice.activity,
      trace: detailSlice.trace,
      runDetails: detailSlice.runDetails,
      loadingRunIds: detailSlice.loadingRunIds,
      runStreams: detailSlice.runStreams,
      deliverables: detailSlice.deliverables,
      why: detailSlice.why,
      isLoading: detailSlice.isLoading,
      stopping: detailSlice.stopping,
      retrying: detailSlice.retrying,
      checkpoints: detailSlice.checkpoints,
      checkpointsIsGitWorkspace: detailSlice.checkpointsIsGitWorkspace,
      rewinding: detailSlice.rewinding,
      branching: detailSlice.branching,
      todos: detailSlice.todos,
      todosLoaded: detailSlice.todosLoaded,
      todosMutating: detailSlice.todosMutating,
      todosError: detailSlice.todosError,
      submittedFeedbackLabels: detailSlice.submittedFeedbackLabels,
    );
    return TicketInspectorPane(
      inspectorTab: layoutSlice.inspectorTab,
      monoFontFamily: layoutSlice.monoFontFamily,
      monoFontSize: layoutSlice.monoFontSize,
      gov: gov,
      detail: detail,
      isAdmin: isAdmin,
      isActiveDockTab: isActive,
      showCloseButton: false,
      onClose: () {
        context.read<RightDockCubit?>()?.closeTicketTab();
        context.read<TicketDetailBloc>().add(const TicketPanelClosed());
        context.read<ShellLayoutCubit>().selectInspectorTab(InspectorTab.tasks);
      },
    );
  }
}

void _openDockFiles(BuildContext actionContext) {
  final resolved = resolveDefaultDockContext(
    selectedTicket: actionContext.read<TicketDetailBloc>().state.ticket,
    selectedProjectScope: actionContext
        .read<TicketBoardCubit>()
        .state
        .selectedProjectScope,
    projects: actionContext.read<GovernanceBloc>().state.projects,
  );
  actionContext.read<RightDockCubit>().openFilesTab(
    rootPath: resolved.path,
    projectName: resolved.projectName,
  );
}

void _openDockDiff(BuildContext actionContext) {
  final layoutState = actionContext.read<ShellLayoutCubit?>()?.state;
  final viewingPlans =
      layoutState?.section == NavSection.work &&
      layoutState?.boardViewMode == 'plans';
  final planDetail = viewingPlans
      ? actionContext.read<PlansBloc?>()?.state.detail
      : null;
  final detailState = actionContext.read<TicketDetailBloc>().state;
  final selectedTicket = detailState.ticket;
  final dockCubit = actionContext.read<RightDockCubit>();
  if (planDetail != null && planDetail.diffTargets.isNotEmpty) {
    dockCubit.openDiffTab(
      targets: planDetail.diffTargets,
      rootPath: planDetail.diffTargets.first.repoPath,
      planId: planDetail.id,
    );
    return;
  }
  if (selectedTicket != null) {
    final ticketDiffTargets = <GitDiffTarget>[];
    final seen = <String>{};
    for (final d in detailState.deliverables) {
      for (final t in d.diffTargets) {
        if (seen.add(t.dedupeKey)) {
          ticketDiffTargets.add(t);
        }
      }
    }
    if (ticketDiffTargets.isNotEmpty) {
      dockCubit.openDiffTab(
        targets: ticketDiffTargets,
        rootPath: ticketDiffTargets.first.repoPath,
        ticketId: selectedTicket.id,
      );
      return;
    }
  }
  if (planDetail != null) {
    final wsTargets = planDetail.targets
        .where((t) => t.kind == 'workspace' && t.path.trim().isNotEmpty)
        .map(
          (t) => GitDiffTarget(
            key: t.key,
            label: t.key,
            repoPath: t.path.trim(),
            scope: 'working',
          ),
        )
        .toList();
    if (wsTargets.isNotEmpty) {
      dockCubit.openDiffTab(
        targets: wsTargets,
        rootPath: wsTargets.first.repoPath,
        planId: planDetail.id,
      );
      return;
    }
  }
  final resolved = resolveDefaultDockContext(
    selectedTicket: selectedTicket,
    selectedProjectScope: actionContext
        .read<TicketBoardCubit>()
        .state
        .selectedProjectScope,
    projects: actionContext.read<GovernanceBloc>().state.projects,
  );
  dockCubit.openDiffTab(
    rootPath: resolved.path,
    projectName: resolved.projectName,
    planId: planDetail?.id,
  );
}

void _openDockTerminal(BuildContext actionContext) {
  final resolved = resolveDefaultDockContext(
    selectedTicket: actionContext.read<TicketDetailBloc>().state.ticket,
    selectedProjectScope: actionContext
        .read<TicketBoardCubit>()
        .state
        .selectedProjectScope,
    projects: actionContext.read<GovernanceBloc>().state.projects,
  );
  actionContext.read<RightDockCubit>().openTerminalTab(
    cwd: resolved.path,
    projectName: resolved.projectName,
  );
}

int? _activePlanDetailId(BuildContext context) {
  final layout = context.read<ShellLayoutCubit?>()?.state;
  if (layout?.section != NavSection.work || layout?.boardViewMode != 'plans') {
    return null;
  }
  final plans = context.read<PlansBloc?>()?.state;
  if (plans?.selectedPlanId == null || plans?.detail == null) return null;
  return plans!.detail!.id;
}

class _EmptyDockLauncher extends StatelessWidget {
  final RightDockState dock;

  const _EmptyDockLauncher({required this.dock});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isAdmin = context.select(
      (ConnectionBloc b) => b.state.user?.admin == true,
    );
    final activePlanId = _activePlanDetailId(context);
    final canOpenTerminal =
        kTerminalNativeSupported && isAdmin && dock.canAddTerminalTab;

    Widget launcherItem({
      required Key key,
      required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback? onTap,
    }) {
      final enabled = onTap != null;
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: FocusableInteractiveControl(
          key: key,
          enabled: enabled,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          onTap: onTap ?? () {},
          builder: (ctx, hovered, _) => Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: enabled && hovered ? tokens.hover : tokens.softCard,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: enabled ? tokens.textPrimary : tokens.textTertiary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.typography.body.sm.copyWith(
                          fontWeight: FontWeight.w500,
                          color: enabled
                              ? tokens.textPrimary
                              : tokens.textTertiary,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        subtitle,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11.5,
                          color: tokens.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (enabled)
                  Icon(
                    FLucideIcons.chevronRight,
                    size: 14,
                    color: tokens.textTertiary,
                  ),
              ],
            ),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      key: const Key('shell.rightDock.launcher'),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SemanticHeading(
            level: 2,
            child: Text(
              '选择右侧面板',
              style: theme.typography.body.md.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '按需打开工具或查看当前会话上下文',
            style: theme.typography.body.xs.copyWith(
              color: tokens.textTertiary,
            ),
          ),
          const SizedBox(height: 16),
          if (activePlanId != null)
            launcherItem(
              key: const Key('shell.rightDock.launch.plan'),
              icon: FLucideIcons.listTodo,
              title: '计划产出与任务',
              subtitle: '查看核心产物、步骤报告与任务列表',
              onTap: () => context.read<RightDockCubit>().openPlanTab(
                planId: activePlanId,
              ),
            ),
          launcherItem(
            key: const Key('shell.rightDock.launch.files'),
            icon: FLucideIcons.folderTree,
            title: '文件浏览器',
            subtitle: '浏览项目目录并预览源码文件',
            onTap: dock.canAddFilesTab ? () => _openDockFiles(context) : null,
          ),
          launcherItem(
            key: const Key('shell.rightDock.launch.diff'),
            icon: FLucideIcons.fileDiff,
            title: 'Git Diff',
            subtitle: '查看工作区或计划/工单代码变更',
            onTap: dock.canAddDiffTab ? () => _openDockDiff(context) : null,
          ),
          launcherItem(
            key: const Key('shell.rightDock.launch.context'),
            icon: FLucideIcons.layers,
            title: '当前上下文',
            subtitle: 'Token 水位、Prompt Cache 与提示词分区',
            onTap: () => context.read<RightDockCubit>().openContextTab(),
          ),
          launcherItem(
            key: const Key('shell.rightDock.launch.terminal'),
            icon: FLucideIcons.terminal,
            title: '终端',
            subtitle: !kTerminalNativeSupported
                ? '当前 Web 端暂不支持'
                : !isAdmin
                ? '仅管理员可用'
                : '在项目工作区中打开终端',
            onTap: canOpenTerminal ? () => _openDockTerminal(context) : null,
          ),
        ],
      ),
    );
  }
}

class _AddTabButton extends StatelessWidget {
  final RightDockState dock;

  const _AddTabButton({required this.dock});

  @override
  Widget build(BuildContext context) {
    final isAdmin = context.select(
      (ConnectionBloc b) => b.state.user?.admin == true,
    );
    return FPopoverMenu(
      menuAnchor: Alignment.topRight,
      childAnchor: Alignment.bottomRight,
      spacing: const FPortalSpacing(6),
      menuBuilder: (menuContext, controller, _) {
        final actionContext = context;
        final activePlanId = _activePlanDetailId(actionContext);
        final hasPlanTab = dock.tabById(RightPanelTab.planIdConst) != null;
        return [
          FItemGroup(
            divider: FItemDivider.none,
            children: [
              if (activePlanId != null && !hasPlanTab)
                FItem(
                  key: const Key('shell.rightDock.add.plan'),
                  prefix: const Icon(FLucideIcons.listTodo, size: 15),
                  title: const Text('计划产出与任务'),
                  onPress: () {
                    controller.hide();
                    actionContext.read<RightDockCubit>().openPlanTab(
                      planId: activePlanId,
                    );
                  },
                ),
              FItem(
                key: const Key('shell.rightDock.add.files'),
                enabled: dock.canAddFilesTab,
                prefix: const Icon(FLucideIcons.folderTree, size: 15),
                title: const Text('文件浏览器'),
                subtitle: dock.canAddFilesTab ? null : const Text('已达标签上限 (8)'),
                onPress: dock.canAddFilesTab
                    ? () {
                        controller.hide();
                        _openDockFiles(actionContext);
                      }
                    : null,
              ),
              FItem(
                key: const Key('shell.rightDock.add.diff'),
                enabled: dock.canAddDiffTab,
                prefix: const Icon(FLucideIcons.fileDiff, size: 15),
                title: const Text('Git Diff'),
                subtitle: dock.canAddDiffTab ? null : const Text('已达标签上限 (8)'),
                onPress: dock.canAddDiffTab
                    ? () {
                        controller.hide();
                        _openDockDiff(actionContext);
                      }
                    : null,
              ),
              FItem(
                key: const Key('shell.rightDock.add.preview'),
                enabled: dock.canAddPreviewTab,
                prefix: const Icon(FLucideIcons.globe, size: 15),
                title: const Text('预览'),
                subtitle: dock.canAddPreviewTab
                    ? null
                    : const Text('已达标签上限 (8)'),
                onPress: dock.canAddPreviewTab
                    ? () {
                        controller.hide();
                        final resolved = resolveDefaultDockContext(
                          selectedTicket: actionContext
                              .read<TicketDetailBloc>()
                              .state
                              .ticket,
                          selectedProjectScope: actionContext
                              .read<TicketBoardCubit>()
                              .state
                              .selectedProjectScope,
                          projects: actionContext
                              .read<GovernanceBloc>()
                              .state
                              .projects,
                        );
                        actionContext.read<RightDockCubit>().openPreviewTab(
                          rootPath: resolved.path,
                          projectName: resolved.projectName,
                        );
                      }
                    : null,
              ),
              FItem(
                key: const Key('shell.rightDock.add.context'),
                prefix: const Icon(FLucideIcons.layers, size: 15),
                title: const Text('当前上下文'),
                onPress: () {
                  controller.hide();
                  actionContext.read<RightDockCubit>().openContextTab();
                },
              ),
              FItem(
                key: const Key('shell.rightDock.add.terminal'),
                enabled:
                    kTerminalNativeSupported &&
                    isAdmin &&
                    dock.canAddTerminalTab,
                prefix: const Icon(FLucideIcons.terminal, size: 15),
                title: const Text('终端'),
                subtitle: !kTerminalNativeSupported
                    ? const Text('当前 Web 端暂不支持')
                    : !isAdmin
                    ? const Text('仅管理员可用')
                    : (!dock.canAddTerminalTab
                          ? const Text('已达终端上限 (4)')
                          : null),
                onPress:
                    kTerminalNativeSupported &&
                        isAdmin &&
                        dock.canAddTerminalTab
                    ? () {
                        controller.hide();
                        _openDockTerminal(actionContext);
                      }
                    : null,
              ),
            ],
          ),
        ];
      },
      builder: (context, controller, _) => AppIconButton(
        key: const Key('shell.rightDock.addTabButton'),
        semanticLabel: '添加标签页',
        variant: FButtonVariant.ghost,
        size: FButtonSizeVariant.xs,
        onPress: controller.toggle,
        child: const Icon(FLucideIcons.plus, size: 15),
      ),
    );
  }
}

class _RenameTerminalDialog extends StatefulWidget {
  final String initialTitle;
  final FDialogStyle style;
  final Animation<double> animation;

  const _RenameTerminalDialog({
    required this.initialTitle,
    required this.style,
    required this.animation,
  });

  @override
  State<_RenameTerminalDialog> createState() => _RenameTerminalDialogState();
}

class _RenameTerminalDialogState extends State<_RenameTerminalDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FDialog(
      style: widget.style,
      animation: widget.animation,
      builder: (_, _) => Semantics(
        role: SemanticsRole.dialog,
        container: true,
        explicitChildNodes: true,
        scopesRoute: true,
        namesRoute: true,
        label: '重命名终端标签',
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SemanticHeading(
                level: 2,
                child: Text(
                  '重命名终端标签',
                  style: context.theme.typography.body.md.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              FTextField(
                control: FTextFieldControl.managed(controller: _controller),
                label: const Text('自定义名称'),
                hint: '留空恢复自动命名',
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  FButton(
                    variant: FButtonVariant.outline,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FButton(
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () => Navigator.of(context).pop(_controller.text),
                    child: const Text('保存'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
