import 'dart:ui' show Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/accessible_popover.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/core/widgets/dock_toolbar.dart';
import 'package:superagent_gui/core/widgets/editorial_card_primitives.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
import 'package:superagent_gui/core/widgets/layout_primitives.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_ui/superagent_ui.dart';

Widget _wrapApp(Widget child) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

void _expectExpanded(WidgetTester tester, Finder triggerFinder, bool expected) {
  final node = tester.getSemantics(triggerFinder);
  expect(
    node.flagsCollection.isExpanded,
    expected ? Tristate.isTrue : Tristate.isFalse,
    reason: 'Expected trigger semantics expanded=$expected',
  );
}

void main() {
  group('AccessiblePopover & AccessiblePopoverMenu', () {
    testWidgets(
      'AccessiblePopover exposes expanded transitions (false -> true -> false), restores focus on Escape, does not force focus on outside tap, and disposes internal FocusNode',
      (tester) async {
        final semantics = tester.ensureSemantics();
        FocusNode? capturedFocusNode;
        try {
          await tester.pumpWidget(
            _wrapApp(
              SizedBox(
                width: 400,
                height: 300,
                child: Align(
                  alignment: Alignment.center,
                  child: AccessiblePopover(
                    reducedMotionOverride: true,
                    contentBuilder: (context, close) =>
                        const Text('Popover body content'),
                    triggerBuilder:
                        (context, expanded, triggerFocusNode, toggle) {
                          capturedFocusNode = triggerFocusNode;
                          return FocusableInteractiveControl(
                            key: const Key('test.popover.trigger'),
                            focusNode: triggerFocusNode,
                            expanded: expanded,
                            semanticLabel: '打开浮层',
                            onTap: toggle,
                            child: const Text('打开浮层'),
                          );
                        },
                  ),
                ),
              ),
            ),
          );

          final trigger = find.byKey(const Key('test.popover.trigger'));
          expect(capturedFocusNode, isNotNull);
          _expectExpanded(tester, trigger, false);

          // Open popover
          await tester.tap(trigger);
          await tester.pumpAndSettle();
          expect(find.text('Popover body content'), findsOneWidget);
          _expectExpanded(tester, trigger, true);

          // Dismiss via Escape -> closes and restores focus to triggerFocusNode
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('Popover body content'), findsNothing);
          _expectExpanded(tester, trigger, false);
          expect(capturedFocusNode!.hasFocus, isTrue);

          // Reopen and dismiss via outside tap -> closes without forcing focus
          await tester.tap(trigger);
          await tester.pumpAndSettle();
          _expectExpanded(tester, trigger, true);
          capturedFocusNode!.unfocus();
          await tester.pump();
          await tester.tapAt(const Offset(5, 5));
          await tester.pumpAndSettle();
          expect(find.text('Popover body content'), findsNothing);
          _expectExpanded(tester, trigger, false);
          expect(capturedFocusNode!.hasFocus, isFalse);

          // Unmount cleanly (verifies internally owned FocusNode disposes cleanly)
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'AccessiblePopoverMenu exposes expanded transitions and restores focus on Escape',
      (tester) async {
        final semantics = tester.ensureSemantics();
        FocusNode? capturedFocusNode;
        try {
          await tester.pumpWidget(
            _wrapApp(
              AccessiblePopoverMenu(
                reducedMotionOverride: true,
                entriesBuilder: (_) => <SaMenuEntry>[
                  SaMenuItem(label: '操作 A', onSelected: () {}),
                  SaMenuItem(label: '操作 B', onSelected: () {}),
                ],
                triggerBuilder: (context, expanded, triggerFocusNode, toggle) {
                  capturedFocusNode = triggerFocusNode;
                  return AppIconButton.compact(
                    key: const Key('test.menu.trigger'),
                    focusNode: triggerFocusNode,
                    expanded: expanded,
                    semanticLabel: '更多选项',
                    onPress: toggle,
                    child: const Icon(LucideIcons.ellipsis, size: 16),
                  );
                },
              ),
            ),
          );

          final trigger = find.byKey(const Key('test.menu.trigger'));
          _expectExpanded(tester, trigger, false);

          await tester.tap(trigger);
          await tester.pumpAndSettle();
          expect(find.text('操作 A'), findsOneWidget);
          _expectExpanded(tester, trigger, true);

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('操作 A'), findsNothing);
          _expectExpanded(tester, trigger, false);
          expect(capturedFocusNode!.hasFocus, isTrue);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'DockToolbar overflow menu exposes expanded state and restores focus on Escape',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapApp(
              SizedBox(
                width: 280,
                child: DockToolbar(
                  leading: const Text('面板'),
                  overflowButtonKey: const Key('test.dock.overflow'),
                  overflowSemanticLabel: '更多面板操作',
                  overflowActions: [
                    DockToolbarAction(
                      icon: LucideIcons.refreshCw,
                      label: '刷新面板',
                      onPress: () {},
                    ),
                  ],
                ),
              ),
            ),
          );

          final trigger = find.byKey(const Key('test.dock.overflow'));
          _expectExpanded(tester, trigger, false);

          await tester.tap(trigger);
          await tester.pumpAndSettle();
          expect(find.text('刷新面板'), findsOneWidget);
          _expectExpanded(tester, trigger, true);

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('刷新面板'), findsNothing);
          _expectExpanded(tester, trigger, false);

          final button = tester.widget<AppIconButton>(trigger);
          expect(button.focusNode?.hasFocus, isTrue);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'CompactActionCluster overflow menu exposes expanded state and restores focus on Escape',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapApp(
              SizedBox(
                width: 260,
                child: CompactActionCluster(
                  collapseBelowWidth: 400,
                  overflowButtonKey: const Key('test.cluster.overflow'),
                  overflowSemanticLabel: '更多操作',
                  primaryAction: CompactActionItem(label: '主要', onPress: () {}),
                  secondaryActions: [
                    CompactActionItem(label: '次要操作', onPress: () {}),
                  ],
                ),
              ),
            ),
          );

          final trigger = find.byKey(const Key('test.cluster.overflow'));
          _expectExpanded(tester, trigger, false);

          await tester.tap(trigger);
          await tester.pumpAndSettle();
          expect(find.text('次要操作'), findsOneWidget);
          _expectExpanded(tester, trigger, true);

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('次要操作'), findsNothing);
          _expectExpanded(tester, trigger, false);

          final button = tester.widget<AppIconButton>(trigger);
          expect(button.focusNode?.hasFocus, isTrue);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'EditorialSnoozeMenu exposes expanded state and restores focus on Escape',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapApp(
              EditorialSnoozeMenu(
                triggerKey: const Key('test.snooze.trigger'),
                onSnooze: (_) {},
              ),
            ),
          );

          final trigger = find.byKey(const Key('test.snooze.trigger'));
          _expectExpanded(tester, trigger, false);

          await tester.tap(trigger);
          await tester.pumpAndSettle();
          expect(find.text('4 小时'), findsOneWidget);
          _expectExpanded(tester, trigger, true);

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('4 小时'), findsNothing);
          _expectExpanded(tester, trigger, false);

          final ghostAction = tester.widget<EditorialGhostAction>(trigger);
          expect(ghostAction.focusNode?.hasFocus, isTrue);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'WorkbenchComposer detached attach menu syncs expanded state via AccessiblePopoverTrigger and restores focus on Escape',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final composerController = WorkbenchComposerController();
        try {
          await tester.pumpWidget(
            _wrapApp(
              SizedBox(
                width: 680,
                child: WorkbenchComposer(
                  controller: composerController,
                  conn: const HubConnectionState(
                    phase: HubConnectionPhase.connected,
                    hubUrl: 'http://127.0.0.1:7788',
                    token: 'tok-test',
                  ),
                  gov: const GovernanceState(),
                  board: const TicketBoardState(),
                  detail: const TicketDetailState(),
                  session: const MainSessionState(),
                  onJumpToMessage: (_) {},
                  onMessageSent: () {},
                ),
              ),
            ),
          );

          final attachTrigger = find.byKey(
            const Key('shell.composer.attachMenuButton'),
          );
          expect(attachTrigger, findsOneWidget);
          _expectExpanded(tester, attachTrigger, false);

          await tester.tap(attachTrigger);
          await tester.pumpAndSettle();
          _expectExpanded(tester, attachTrigger, true);

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          _expectExpanded(tester, attachTrigger, false);

          final button = tester.widget<AppIconButton>(attachTrigger);
          expect(button.focusNode?.hasFocus, isTrue);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          composerController.dispose();
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'AccessiblePopover and AccessiblePopoverMenu safely transition childFocusNode and controller from null to non-null without disposing in-use nodes',
      (tester) async {
        final externalFocusNode = FocusNode(debugLabel: 'externalPopoverFocus');
        final externalMenuFocusNode = FocusNode(
          debugLabel: 'externalMenuFocus',
        );
        final externalController = SaPopoverController();
        final externalMenuController = SaPopoverController();

        try {
          Widget buildHarness({
            FocusNode? popoverFocus,
            SaPopoverController? popoverController,
            FocusNode? menuFocus,
            SaPopoverController? menuController,
          }) {
            return _wrapApp(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AccessiblePopover(
                    reducedMotionOverride: true,
                    childFocusNode: popoverFocus,
                    controller: popoverController,
                    contentBuilder: (context, close) =>
                        const Text('Swapped popover body'),
                    triggerBuilder:
                        (context, expanded, triggerFocusNode, toggle) =>
                            FocusableInteractiveControl(
                              key: const Key('test.swap.popover.trigger'),
                              focusNode: triggerFocusNode,
                              expanded: expanded,
                              semanticLabel: '切换浮层',
                              onTap: toggle,
                              child: const Text('切换浮层'),
                            ),
                  ),
                  const SizedBox(width: 12),
                  AccessiblePopoverMenu(
                    reducedMotionOverride: true,
                    childFocusNode: menuFocus,
                    controller: menuController,
                    entriesBuilder: (_) => <SaMenuEntry>[
                      SaMenuItem(label: '切换菜单项', onSelected: () {}),
                    ],
                    triggerBuilder:
                        (context, expanded, triggerFocusNode, toggle) =>
                            AppIconButton.compact(
                              key: const Key('test.swap.menu.trigger'),
                              focusNode: triggerFocusNode,
                              expanded: expanded,
                              semanticLabel: '切换菜单',
                              onPress: toggle,
                              child: const Icon(LucideIcons.ellipsis, size: 16),
                            ),
                  ),
                ],
              ),
            );
          }

          // Initially mount with null childFocusNode and null controller
          await tester.pumpWidget(buildHarness());

          // Transition both from null -> non-null (previously triggered
          // "used after being disposed" in debug mode during didUpdateWidget)
          await tester.pumpWidget(
            buildHarness(
              popoverFocus: externalFocusNode,
              popoverController: externalController,
              menuFocus: externalMenuFocusNode,
              menuController: externalMenuController,
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          // Verify external controller & focus node work for popover
          externalController.show();
          await tester.pumpAndSettle();
          expect(find.text('Swapped popover body'), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('Swapped popover body'), findsNothing);
          expect(externalFocusNode.hasFocus, isTrue);

          // Verify external controller & focus node work for menu
          externalMenuController.show();
          await tester.pumpAndSettle();
          expect(find.text('切换菜单项'), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('切换菜单项'), findsNothing);
          expect(externalMenuFocusNode.hasFocus, isTrue);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          externalFocusNode.dispose();
          externalMenuFocusNode.dispose();
          externalController.dispose();
          externalMenuController.dispose();
        }
      },
    );

    testWidgets(
      'AccessiblePopover and AccessiblePopoverMenu invoke triggerBuilder once per open/close transition without redundant ListenableBuilder rebuilds',
      (tester) async {
        final popoverController = SaPopoverController();
        final menuController = SaPopoverController();
        var popoverBuilds = 0;
        var menuBuilds = 0;

        try {
          await tester.pumpWidget(
            _wrapApp(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AccessiblePopover(
                    reducedMotionOverride: true,
                    controller: popoverController,
                    contentBuilder: (context, close) =>
                        const Text('Single build popover'),
                    triggerBuilder:
                        (context, expanded, triggerFocusNode, toggle) {
                          popoverBuilds++;
                          return FocusableInteractiveControl(
                            key: const Key('test.single.popover.trigger'),
                            focusNode: triggerFocusNode,
                            expanded: expanded,
                            semanticLabel: '单次重建浮层',
                            onTap: toggle,
                            child: const Text('单次重建浮层'),
                          );
                        },
                  ),
                  const SizedBox(width: 12),
                  AccessiblePopoverMenu(
                    reducedMotionOverride: true,
                    controller: menuController,
                    entriesBuilder: (_) => <SaMenuEntry>[
                      SaMenuItem(label: '单次重建菜单项', onSelected: () {}),
                    ],
                    triggerBuilder:
                        (context, expanded, triggerFocusNode, toggle) {
                          menuBuilds++;
                          return AppIconButton.compact(
                            key: const Key('test.single.menu.trigger'),
                            focusNode: triggerFocusNode,
                            expanded: expanded,
                            semanticLabel: '单次重建菜单',
                            onPress: toggle,
                            child: const Icon(LucideIcons.ellipsis, size: 16),
                          );
                        },
                  ),
                ],
              ),
            ),
          );

          expect(popoverBuilds, 1);
          expect(menuBuilds, 1);

          popoverController.show();
          await tester.pump();
          expect(popoverBuilds, 2);

          popoverController.hide();
          await tester.pump();
          expect(popoverBuilds, 3);

          menuController.show();
          await tester.pump();
          expect(menuBuilds, 2);

          menuController.hide();
          await tester.pump();
          expect(menuBuilds, 3);

          await tester.pumpAndSettle();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          popoverController.dispose();
          menuController.dispose();
        }
      },
    );
  });
}
