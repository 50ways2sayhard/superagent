import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/platform/macos_window_chrome.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../../tickets/state/ticket_detail_bloc.dart';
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

/// Tools-only Right Dock multi-tab container: a 52px dock tab bar (pinned
/// `当前上下文` plus dynamic files/terminal tabs) above a state-preserving
/// `IndexedStack`.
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
              color: context.visualTokens.canvas,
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
            child: IndexedStack(
              index: dock.activeIndex,
              children: [
                for (final tab in dock.tabs)
                  KeyedSubtree(
                    key: ValueKey(tab.id),
                    child: switch (tab.kind) {
                      RightPanelTabKind.context => const ActiveContextDockTab(),
                      RightPanelTabKind.files => Builder(
                        builder: (ctx) {
                          final layout = ctx.watch<ShellLayoutCubit>().state;
                          final conn = ctx.watch<ConnectionBloc>().state;
                          final gov = ctx.watch<GovernanceBloc>().state;
                          return FileBrowserTab(
                            key: ValueKey('files-${tab.id}'),
                            tab: tab,
                            layout: layout,
                            conn: conn,
                            gov: gov,
                            onInsertFileMention: onInsertFileMention,
                            onQuoteFromFile: onQuoteFromFile,
                            onOpenTerminalAtPath: (cwd, projectName) =>
                                ctx.read<RightDockCubit>().openTerminalTab(
                                  cwd: cwd,
                                  projectName: projectName,
                                ),
                          );
                        },
                      ),
                      RightPanelTabKind.diff => Builder(
                        builder: (ctx) {
                          final layout = ctx.watch<ShellLayoutCubit>().state;
                          final gov = ctx.watch<GovernanceBloc>().state;
                          return GitDiffTab(
                            key: ValueKey('diff-${tab.id}'),
                            tab: tab,
                            layout: layout,
                            gov: gov,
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
                      RightPanelTabKind.preview => Builder(
                        builder: (ctx) {
                          final gov = ctx.watch<GovernanceBloc>().state;
                          final isAdmin = ctx.select(
                            (ConnectionBloc b) => b.state.user?.admin == true,
                          );
                          final canStartServer =
                              kTerminalNativeSupported && isAdmin;
                          final unavailableReason = !kTerminalNativeSupported
                              ? '当前 Web 端暂不支持内置终端启动服务'
                              : !isAdmin
                              ? '仅管理员可在终端启动服务'
                              : null;
                          return PreviewTab(
                            key: ValueKey('preview-${tab.id}'),
                            tabId: tab.id,
                            initialUrl: tab.previewUrl,
                            openSeq: tab.openSeq,
                            projectName: tab.projectName,
                            rootPath: tab.rootPath,
                            projects: gov.projects,
                            canStartDevServer: canStartServer,
                            devServerUnavailableReason: unavailableReason,
                            onStartDevServer: canStartServer
                                ? ({
                                    String? cwd,
                                    String? projectName,
                                    required String command,
                                  }) {
                                    ctx.read<RightDockCubit>().openTerminalTab(
                                      cwd: cwd,
                                      projectName: projectName,
                                      runCommand: command,
                                    );
                                  }
                                : null,
                            onUrlChanged: (url) => ctx
                                .read<RightDockCubit?>()
                                ?.updateTab(tab.id, previewUrl: url),
                          );
                        },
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

class _DockTabChip extends StatelessWidget {
  final RightPanelTab tab;
  final ({String title, String tooltip}) label;
  final bool active;

  const _DockTabChip({
    super.key,
    required this.tab,
    required this.label,
    required this.active,
  });

  IconData get _icon => switch (tab.kind) {
    RightPanelTabKind.context => FLucideIcons.pin,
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
    final chipKey = tab.pinned
        ? const Key('shell.rightDock.tab.context')
        : Key('shell.rightDock.tab.${tab.id}');
    Widget chip = FocusableInteractiveControl(
      key: chipKey,
      button: true,
      selected: active,
      excludeSemantics: false,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      onTap: () => cubit.selectTab(tab.id),
      builder: (context, hovered, _) => Container(
        constraints: const BoxConstraints(minHeight: 32),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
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
                    constraints: const BoxConstraints(maxWidth: 160),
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
            if (isTerminal) ...[
              const SizedBox(width: 2),
              _TabRenameButton(
                tabId: tab.id,
                onPress: () => _renameTerminal(context),
              ),
            ],
            if (!tab.pinned) ...[
              const SizedBox(width: 2),
              _TabCloseButton(tabId: tab.id),
            ],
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
        return [
          FItemGroup(
            divider: FItemDivider.none,
            children: [
              FItem(
                key: const Key('shell.rightDock.add.files'),
                enabled: dock.canAddFilesTab,
                prefix: const Icon(FLucideIcons.folderTree, size: 15),
                title: const Text('文件浏览器'),
                subtitle: dock.canAddFilesTab ? null : const Text('已达标签上限 (8)'),
                onPress: dock.canAddFilesTab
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
                        actionContext.read<RightDockCubit>().openFilesTab(
                          rootPath: resolved.path,
                          projectName: resolved.projectName,
                        );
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
                        final layoutState = actionContext
                            .read<ShellLayoutCubit?>()
                            ?.state;
                        final viewingPlans =
                            layoutState?.section == NavSection.work &&
                            layoutState?.boardViewMode == 'plans';
                        final planDetail = viewingPlans
                            ? actionContext.read<PlansBloc?>()?.state.detail
                            : null;
                        final detailState = actionContext
                            .read<TicketDetailBloc>()
                            .state;
                        final selectedTicket = detailState.ticket;
                        final dockCubit = actionContext.read<RightDockCubit>();
                        if (planDetail != null &&
                            planDetail.diffTargets.isNotEmpty) {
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
                              .where(
                                (t) =>
                                    t.kind == 'workspace' &&
                                    t.path.trim().isNotEmpty,
                              )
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
                          projects: actionContext
                              .read<GovernanceBloc>()
                              .state
                              .projects,
                        );
                        dockCubit.openDiffTab(
                          rootPath: resolved.path,
                          projectName: resolved.projectName,
                          planId: planDetail?.id,
                        );
                      }
                    : null,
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
                        actionContext.read<RightDockCubit>().openTerminalTab(
                          cwd: resolved.path,
                          projectName: resolved.projectName,
                        );
                      }
                    : null,
              ),
              FItem(
                key: const Key('shell.rightDock.add.preview'),
                enabled: dock.canAddPreviewTab,
                prefix: const Icon(FLucideIcons.globe, size: 15),
                title: const Text('预览'),
                subtitle: !dock.canAddPreviewTab
                    ? Text(
                        dock.previewTabCount >= RightDockState.maxPreviewTabs
                            ? '已达预览上限 (${RightDockState.maxPreviewTabs})'
                            : '已达标签上限 (${RightDockState.maxDynamicTabs})',
                      )
                    : null,
                onPress: dock.canAddPreviewTab
                    ? () {
                        controller.hide();
                        final projects = actionContext
                            .read<GovernanceBloc>()
                            .state
                            .projects;
                        final resolved = resolveDefaultDockContext(
                          selectedTicket: actionContext
                              .read<TicketDetailBloc>()
                              .state
                              .ticket,
                          selectedProjectScope: actionContext
                              .read<TicketBoardCubit>()
                              .state
                              .selectedProjectScope,
                          projects: projects,
                        );
                        String? previewUrl;
                        if (resolved.projectName != null) {
                          for (final p in projects) {
                            if (p.name == resolved.projectName &&
                                (p.previewUrl?.isNotEmpty ?? false)) {
                              previewUrl = p.previewUrl;
                              break;
                            }
                          }
                        }
                        actionContext.read<RightDockCubit>().openPreviewTab(
                          url: previewUrl,
                          projectName: resolved.projectName,
                          rootPath: resolved.path,
                        );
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
    );
  }
}
