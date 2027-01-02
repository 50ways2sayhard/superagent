import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/platform/directory_picker.dart';
import '../../../../core/platform/macos_window_chrome.dart';
import '../../../../core/widgets/accessible_popover.dart';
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
import '../../../../core/widgets/app_dialog.dart';

/// Unified single Right Dock multi-tab container: a 52px tab bar (contextual
/// `计划产出与任务` / `工单详情` plus on-demand `当前上下文`, files, diff, and
/// terminal tabs) above a state-preserving `IndexedStack`, or a clean launcher
/// menu when no tabs are open.
class RightDockPane extends StatelessWidget {
  final WindowSizeClass sizeClass;
  final bool isDockVisible;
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
    this.isDockVisible = true,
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
                  const SizedBox(width: 14),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsetsDirectional.fromSTEB(0, 0, 4, 0),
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
                        variant: SaButtonVariant.ghost,
                        size: SaButtonSize.xs,
                        onPress: () => context
                            .read<ShellLayoutCubit>()
                            .toggleRightInspectorWide(),
                        child: Icon(
                          rightInspectorWide
                              ? LucideIcons.minimize2
                              : LucideIcons.maximize2,
                          size: 14,
                        ),
                      ),
                    ),
                  AppIconButton(
                    key: const Key('shell.closeRightInspectorButton'),
                    semanticLabel: '收起右侧面板',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: () => context
                        .read<ShellLayoutCubit>()
                        .toggleRightInspector(sizeClass: sizeClass),
                    child: const Icon(LucideIcons.x, size: 14),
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
                                  isActive:
                                      isDockVisible &&
                                      tab.id == dock.activeTabId,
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
  bool _hovered = false;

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
    RightPanelTabKind.plan => LucideIcons.listTodo,
    RightPanelTabKind.ticket => LucideIcons.ticket,
    RightPanelTabKind.context => LucideIcons.layers,
    RightPanelTabKind.files => LucideIcons.folderTree,
    RightPanelTabKind.diff => LucideIcons.fileDiff,
    RightPanelTabKind.terminal => LucideIcons.terminal,
    RightPanelTabKind.preview => LucideIcons.globe,
  };

  Future<void> _renameTerminal(BuildContext context) async {
    final cubit = context.read<RightDockCubit>();
    final saved = await showAppDialog<String>(
      context: context,
      builder: (dialogCtx) =>
          _RenameTerminalDialog(initialTitle: tab.customTitle ?? ''),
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
    Widget chip = MouseRegion(
      opaque: false,
      onEnter: (_) {
        if (!_hovered && mounted) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered && mounted) setState(() => _hovered = false);
      },
      child: Container(
        constraints: const BoxConstraints(minHeight: 30),
        padding: EdgeInsets.fromLTRB(9, 3, tab.pinned ? 9 : 3, 3),
        decoration: BoxDecoration(
          color: active
              ? context.visualTokens.active
              : _hovered
              ? context.visualTokens.hover
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            FocusableInteractiveControl(
              key: chipKey,
              button: true,
              selected: active,
              semanticLabel: label.title,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              onTap: () => cubit.selectTab(tab.id),
              child: GestureDetector(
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
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w500,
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
          padding: const EdgeInsets.symmetric(vertical: 9),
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
          LucideIcons.pencil,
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
        variant: SaButtonVariant.ghost,
        size: SaButtonSize.xs,
        onPress: () => context.read<RightDockCubit>().closeTab(tabId),
        child: Icon(
          LucideIcons.x,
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
  final viewingPlans = layoutState?.section == NavSection.plans;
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

void _openDockPreview(BuildContext actionContext) {
  final resolved = resolveDefaultDockContext(
    selectedTicket: actionContext.read<TicketDetailBloc>().state.ticket,
    selectedProjectScope: actionContext
        .read<TicketBoardCubit>()
        .state
        .selectedProjectScope,
    projects: actionContext.read<GovernanceBloc>().state.projects,
  );
  actionContext.read<RightDockCubit>().openPreviewTab(
    rootPath: resolved.path,
    projectName: resolved.projectName,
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
  if (layout?.section != NavSection.plans) {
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
    final isAdmin = context.select(
      (ConnectionBloc b) => b.state.user?.admin == true,
    );
    final activePlanId = _activePlanDetailId(context);
    final canOpenTerminal =
        kTerminalNativeSupported && isAdmin && dock.canAddTerminalTab;

    final t = context.saTokens;
    final groupRadius = BorderRadius.circular(SaTokens.radiusDefault);

    Widget launcherRow({
      required Key key,
      required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback? onTap,
      required bool showBottomDivider,
    }) {
      final enabled = onTap != null;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FocusableInteractiveControl(
            key: key,
            button: true,
            enabled: enabled,
            semanticLabel: title,
            borderRadius: BorderRadius.zero,
            onTap: onTap ?? () {},
            builder: (ctx, hovered, _) => AnimatedContainer(
              duration: SaMotion.navRow,
              curve: SaMotion.linear,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              color: enabled && hovered ? t.surfaceContainerLow : t.surface,
              child: Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: t.surfaceContainer,
                      borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      icon,
                      size: 14,
                      color: enabled ? t.onSurface : t.outline,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          textHeightBehavior: SaTypography.textHeightBehavior,
                          style: SaTypography.labelMd.copyWith(
                            fontWeight: SaTypography.weightMedium,
                            color: enabled ? t.onSurface : t.outline,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          subtitle,
                          textHeightBehavior: SaTypography.textHeightBehavior,
                          style: SaTypography.bodySm.copyWith(
                            fontSize: 11.5,
                            color: t.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (enabled)
                    Icon(
                      LucideIcons.chevronRight,
                      size: 14,
                      color: hovered ? t.onSurface : t.outline,
                    ),
                ],
              ),
            ),
          ),
          if (showBottomDivider) Container(height: 1, color: t.outlineVariant),
        ],
      );
    }

    final items =
        <
          ({
            Key key,
            IconData icon,
            String title,
            String subtitle,
            VoidCallback? onTap,
          })
        >[
          if (activePlanId != null)
            (
              key: const Key('shell.rightDock.launch.plan'),
              icon: LucideIcons.listTodo,
              title: '计划产出与任务',
              subtitle: '查看核心产物、步骤报告与任务列表',
              onTap: () => context.read<RightDockCubit>().openPlanTab(
                planId: activePlanId,
              ),
            ),
          (
            key: const Key('shell.rightDock.launch.files'),
            icon: LucideIcons.folderTree,
            title: '文件浏览器',
            subtitle: '浏览项目目录并预览源码文件',
            onTap: dock.canAddFilesTab ? () => _openDockFiles(context) : null,
          ),
          (
            key: const Key('shell.rightDock.launch.diff'),
            icon: LucideIcons.fileDiff,
            title: 'Git Diff',
            subtitle: '查看工作区或计划/工单代码变更',
            onTap: dock.canAddDiffTab ? () => _openDockDiff(context) : null,
          ),
          (
            key: const Key('shell.rightDock.launch.preview'),
            icon: LucideIcons.globe,
            title: '预览',
            subtitle: '预览本地开发服务与实时日志',
            onTap: dock.canAddPreviewTab
                ? () => _openDockPreview(context)
                : null,
          ),
          (
            key: const Key('shell.rightDock.launch.context'),
            icon: LucideIcons.layers,
            title: '当前上下文',
            subtitle: 'Token 水位、Prompt Cache 与提示词分区',
            onTap: () => context.read<RightDockCubit>().openContextTab(),
          ),
          (
            key: const Key('shell.rightDock.launch.terminal'),
            icon: LucideIcons.terminal,
            title: '终端',
            subtitle: !kTerminalNativeSupported
                ? '当前 Web 端暂不支持'
                : !isAdmin
                ? '仅管理员可用'
                : '在项目工作区中打开终端',
            onTap: canOpenTerminal ? () => _openDockTerminal(context) : null,
          ),
        ];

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
              textHeightBehavior: SaTypography.textHeightBehavior,
              style: SaTypography.labelLg.copyWith(
                fontWeight: SaTypography.weightSemibold,
                color: t.onSurface,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '按需打开工具或查看当前会话上下文',
            textHeightBehavior: SaTypography.textHeightBehavior,
            style: SaTypography.bodySm.copyWith(color: t.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          Container(
            decoration: BoxDecoration(
              color: t.surface,
              borderRadius: groupRadius,
            ),
            foregroundDecoration: BoxDecoration(
              borderRadius: groupRadius,
              border: Border.all(color: t.outlineVariant),
            ),
            child: ClipRRect(
              borderRadius: groupRadius,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < items.length; i++)
                    launcherRow(
                      key: items[i].key,
                      icon: items[i].icon,
                      title: items[i].title,
                      subtitle: items[i].subtitle,
                      onTap: items[i].onTap,
                      showBottomDivider: i < items.length - 1,
                    ),
                ],
              ),
            ),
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
    return AccessiblePopoverMenu(
      alignEnd: true,
      popupGap: 6,
      entriesBuilder: (_) {
        final actionContext = context;
        final activePlanId = _activePlanDetailId(actionContext);
        final hasPlanTab = dock.tabById(RightPanelTab.planIdConst) != null;
        return <SaMenuEntry>[
          if (activePlanId != null && !hasPlanTab)
            SaMenuItem(
              key: const Key('shell.rightDock.add.plan'),
              icon: const Icon(LucideIcons.listTodo, size: 15),
              label: '计划产出与任务',
              onSelected: () => actionContext
                  .read<RightDockCubit>()
                  .openPlanTab(planId: activePlanId),
            ),
          SaMenuItem(
            key: const Key('shell.rightDock.add.files'),
            enabled: dock.canAddFilesTab,
            icon: const Icon(LucideIcons.folderTree, size: 15),
            label: '文件浏览器',
            subtitle: dock.canAddFilesTab ? null : '已达标签上限 (8)',
            onSelected: () => _openDockFiles(actionContext),
          ),
          SaMenuItem(
            key: const Key('shell.rightDock.add.diff'),
            enabled: dock.canAddDiffTab,
            icon: const Icon(LucideIcons.fileDiff, size: 15),
            label: 'Git Diff',
            subtitle: dock.canAddDiffTab ? null : '已达标签上限 (8)',
            onSelected: () => _openDockDiff(actionContext),
          ),
          SaMenuItem(
            key: const Key('shell.rightDock.add.preview'),
            enabled: dock.canAddPreviewTab,
            icon: const Icon(LucideIcons.globe, size: 15),
            label: '预览',
            subtitle: dock.canAddPreviewTab ? null : '已达标签上限 (8)',
            onSelected: () => _openDockPreview(actionContext),
          ),
          SaMenuItem(
            key: const Key('shell.rightDock.add.context'),
            icon: const Icon(LucideIcons.layers, size: 15),
            label: '当前上下文',
            onSelected: () =>
                actionContext.read<RightDockCubit>().openContextTab(),
          ),
          SaMenuItem(
            key: const Key('shell.rightDock.add.terminal'),
            enabled:
                kTerminalNativeSupported && isAdmin && dock.canAddTerminalTab,
            icon: const Icon(LucideIcons.terminal, size: 15),
            label: '终端',
            subtitle: !kTerminalNativeSupported
                ? '当前 Web 端暂不支持'
                : !isAdmin
                ? '仅管理员可用'
                : (!dock.canAddTerminalTab ? '已达终端上限 (4)' : null),
            onSelected: () => _openDockTerminal(actionContext),
          ),
        ];
      },
      triggerBuilder: (context, expanded, triggerFocusNode, toggle) =>
          AppIconButton(
            key: const Key('shell.rightDock.addTabButton'),
            focusNode: triggerFocusNode,
            expanded: expanded,
            semanticLabel: '添加标签页',
            variant: SaButtonVariant.ghost,
            size: SaButtonSize.xs,
            onPress: toggle,
            child: const Icon(LucideIcons.plus, size: 15),
          ),
    );
  }
}

class _RenameTerminalDialog extends StatefulWidget {
  final String initialTitle;

  const _RenameTerminalDialog({required this.initialTitle});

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
    return SaDialog.custom(
      semanticLabel: '重命名终端标签',
      namesRoute: true,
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
            SaTextField(
              controller: _controller,
              labelWidget: const Text('自定义名称'),
              hint: '留空恢复自动命名',
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                SaButton.custom(
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                const SizedBox(width: 8),
                SaButton.custom(
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => Navigator.of(context).pop(_controller.text),
                  child: const Text('保存'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
