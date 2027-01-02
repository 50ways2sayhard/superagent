import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/composer_reply_target.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/pasteboard_images.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/search/structured_search_query.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/core/widgets/editorial_card_primitives.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
import 'package:superagent_gui/core/widgets/layout_primitives.dart';
import 'package:superagent_gui/core/widgets/mermaid_code_block.dart';
import 'package:superagent_gui/core/widgets/structured_search_bar.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/cards/control_action_receipt_strip.dart';
import 'package:superagent_gui/features/conversation/ui/cards/inline_question_card.dart';
import 'package:superagent_gui/features/conversation/ui/chat_scroll_coordinator.dart';
import 'package:superagent_gui/features/conversation/ui/child_report_receipt_tile.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_minimap.dart';
import 'package:superagent_gui/features/conversation/ui/lazy_conversation_list.dart';
import 'package:superagent_gui/features/conversation/ui/main_session_progress.dart';
import 'package:superagent_gui/features/git_diff/state/review_comment.dart';
import 'package:superagent_gui/features/git_diff/ui/git_diff_tab.dart';
import 'package:superagent_gui/features/git_diff/ui/git_pr_action_bar.dart';
import 'package:superagent_gui/features/git_diff/ui/inline_review_widgets.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/active_plans_composer_strip.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_conversation_tab.dart';
import 'package:superagent_gui/features/plans/ui/plan_metadata_strip.dart';
import 'package:superagent_gui/features/plans/ui/plan_steps_graph.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/composer_mentions.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/features/shell/ui/dialogs/directory_picker_dialog.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/ticket_execution_view.dart';
import 'package:superagent_gui/features/tickets/ui/detail/ticket_session_progress.dart';
import 'package:superagent_gui/features/tickets/ui/detail/worker_stream_tab.dart';
import 'package:superagent_gui/features/tickets/ui/shared/ticket_list_tile.dart';

import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

const String _kTinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

Widget _wrapTestApp(Widget child) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

void _expectMinTarget(WidgetTester tester, Finder finder, String label) {
  expect(finder, findsOneWidget, reason: 'Expected to find $label');
  final size = tester.getSize(finder);
  expect(
    size.width,
    greaterThanOrEqualTo(AppVisualTokens.minTargetSize),
    reason: '$label width ${size.width} < ${AppVisualTokens.minTargetSize}',
  );
  expect(
    size.height,
    greaterThanOrEqualTo(AppVisualTokens.minTargetSize),
    reason: '$label height ${size.height} < ${AppVisualTokens.minTargetSize}',
  );
}

void _expectNonOverlapping(Rect a, Rect b, String aLabel, String bLabel) {
  final overlap = a.intersect(b);
  expect(
    overlap.width <= 0 || overlap.height <= 0,
    isTrue,
    reason: '$aLabel ($a) overlaps $bLabel ($b)',
  );
}

Future<
  ({
    ConnectionBloc conn,
    ShellLayoutCubit layout,
    RightDockCubit dock,
    TicketBoardCubit board,
    FakeTransport fake,
  })
>
_pumpConnectedShell(
  WidgetTester tester, {
  FakeTransport? fake,
  String? selectedProjectScope,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final storage = ConnectionStorage(prefs);
  final transport =
      fake ??
      FakeTransport(
        initialProjects: const [
          ProjectView(
            name: 'demo',
            kind: 'local',
            path: '/tmp/demo',
            ownerRole: 'coder',
          ),
        ],
      );
  final conn = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => transport,
    storage: storage,
  );
  final layout = ShellLayoutCubit(storage: storage);
  layout.setThemeOverride(false);
  final terminalRegistry = TerminalSessionRegistry(
    connection: conn,
    adapterFactory: FakeTerminalEmulatorAdapter.new,
  );
  final dock = RightDockCubit(
    connection: conn,
    onTabClosed: (tab) => terminalRegistry.disposeTabById(tab.id),
    onReset: (tabs) => terminalRegistry.disposeAllByIds(tabs.map((t) => t.id)),
  );
  final board = TicketBoardCubit(connection: conn);

  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    terminalRegistry.dispose();
    board.close();
    dock.close();
    layout.close();
    conn.close();
  });

  await tester.pumpWidget(
    SuperAgentGuiApp(
      connectionBloc: conn,
      layoutCubit: layout,
      rightDockCubit: dock,
      ticketBoardCubit: board,
      terminalSessionRegistry: terminalRegistry,
    ),
  );
  await tester.pumpAndSettle();
  conn.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:7788',
      token: 'tok-alice',
    ),
  );
  await tester.pumpAndSettle();
  if (selectedProjectScope != null) {
    board.projectScopeChanged(selectedProjectScope);
    await tester.pumpAndSettle();
  }

  return (
    conn: conn,
    layout: layout,
    dock: dock,
    board: board,
    fake: transport,
  );
}

void main() {
  group('AppVisualTokens & MinTargetBox', () {
    test('AppVisualTokens.minTargetSize equals 24.0', () {
      expect(AppVisualTokens.minTargetSize, 24.0);
    });

    testWidgets(
      'MinTargetBox expands small child to 24x24, centers it, and captures corner taps',
      (tester) async {
        var taps = 0;
        await tester.pumpWidget(
          _wrapTestApp(
            GestureDetector(
              key: const Key('target.small'),
              onTap: () => taps++,
              child: const MinTargetBox(
                child: SizedBox(
                  key: Key('target.innerIcon'),
                  width: 12,
                  height: 12,
                ),
              ),
            ),
          ),
        );

        final outerRect = tester.getRect(find.byKey(const Key('target.small')));
        final innerRect = tester.getRect(
          find.byKey(const Key('target.innerIcon')),
        );
        expect(outerRect.width, 24.0);
        expect(outerRect.height, 24.0);
        expect(innerRect.center, outerRect.center);

        // Tap inside the outer 24x24 box but outside the inner 12x12 child.
        await tester.tapAt(outerRect.topLeft + const Offset(2, 2));
        expect(taps, 1);
      },
    );

    testWidgets('MinTargetBox preserves larger child dimensions', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapTestApp(
          const MinTargetBox(
            key: Key('target.large'),
            child: SizedBox(width: 48, height: 30),
          ),
        ),
      );

      final size = tester.getSize(find.byKey(const Key('target.large')));
      expect(size, const Size(48, 30));
    });

    testWidgets(
      'MinTargetBox resolves directional alignment in LTR and RTL and updates dynamically',
      (tester) async {
        Widget buildBox(TextDirection direction, AlignmentGeometry alignment) {
          return _wrapTestApp(
            Directionality(
              textDirection: direction,
              child: MinTargetBox(
                key: const Key('target.dir'),
                alignment: alignment,
                child: const SizedBox(
                  key: Key('target.dir.child'),
                  width: 10,
                  height: 10,
                ),
              ),
            ),
          );
        }

        // LTR centerStart -> left edge, vertically centered.
        await tester.pumpWidget(
          buildBox(TextDirection.ltr, AlignmentDirectional.centerStart),
        );
        var outer = tester.getRect(find.byKey(const Key('target.dir')));
        var inner = tester.getRect(find.byKey(const Key('target.dir.child')));
        expect(outer.size, const Size(24, 24));
        expect(inner.left, outer.left);
        expect(inner.center.dy, outer.center.dy);

        // Switch dynamically to RTL -> centerStart flips to right edge.
        await tester.pumpWidget(
          buildBox(TextDirection.rtl, AlignmentDirectional.centerStart),
        );
        outer = tester.getRect(find.byKey(const Key('target.dir')));
        inner = tester.getRect(find.byKey(const Key('target.dir.child')));
        expect(inner.right, outer.right);
        expect(inner.center.dy, outer.center.dy);

        // RTL topEnd -> top-left corner.
        await tester.pumpWidget(
          buildBox(TextDirection.rtl, AlignmentDirectional.topEnd),
        );
        outer = tester.getRect(find.byKey(const Key('target.dir')));
        inner = tester.getRect(find.byKey(const Key('target.dir.child')));
        expect(inner.topLeft, outer.topLeft);
      },
    );

    testWidgets(
      'MinTargetBox supports non-centered alignments, dynamic minSize, and intrinsics',
      (tester) async {
        await tester.pumpWidget(
          _wrapTestApp(
            const MinTargetBox(
              key: Key('target.nonCenter'),
              alignment: Alignment.bottomRight,
              child: SizedBox(
                key: Key('target.nonCenter.child'),
                width: 8,
                height: 8,
              ),
            ),
          ),
        );
        var outer = tester.getRect(find.byKey(const Key('target.nonCenter')));
        var inner = tester.getRect(
          find.byKey(const Key('target.nonCenter.child')),
        );
        expect(outer.size, const Size(24, 24));
        expect(inner.bottomRight, outer.bottomRight);

        // Dynamically update alignment and minSize via updateRenderObject.
        await tester.pumpWidget(
          _wrapTestApp(
            const MinTargetBox(
              key: Key('target.nonCenter'),
              minSize: 32,
              alignment: Alignment.topLeft,
              child: SizedBox(
                key: Key('target.nonCenter.child'),
                width: 8,
                height: 8,
              ),
            ),
          ),
        );
        outer = tester.getRect(find.byKey(const Key('target.nonCenter')));
        inner = tester.getRect(find.byKey(const Key('target.nonCenter.child')));
        expect(outer.size, const Size(32, 32));
        expect(inner.topLeft, outer.topLeft);

        // IntrinsicWidth / IntrinsicHeight and tight clamping below minSize.
        await tester.pumpWidget(
          _wrapTestApp(
            const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                IntrinsicWidth(
                  child: IntrinsicHeight(
                    child: MinTargetBox(
                      key: Key('target.intrinsic'),
                      child: SizedBox(width: 10, height: 10),
                    ),
                  ),
                ),
                SizedBox(
                  width: 16,
                  height: 16,
                  child: MinTargetBox(
                    key: Key('target.clamped'),
                    child: SizedBox(width: 10, height: 10),
                  ),
                ),
              ],
            ),
          ),
        );
        expect(
          tester.getSize(find.byKey(const Key('target.intrinsic'))),
          const Size(24, 24),
        );
        expect(
          tester.getSize(find.byKey(const Key('target.clamped'))),
          const Size(16, 16),
        );
      },
    );
  });

  group('EditorialGhostAction minimum target size', () {
    testWidgets(
      'default, compact, icon-only, and snooze trigger are >= 24x24',
      (tester) async {
        await tester.pumpWidget(
          _wrapTestApp(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                EditorialGhostAction(
                  key: const Key('ghost.default'),
                  icon: LucideIcons.quote,
                  label: '引用',
                  onTap: () {},
                ),
                const SizedBox(width: 4),
                EditorialGhostAction(
                  key: const Key('ghost.compact'),
                  icon: LucideIcons.quote,
                  label: '引用',
                  compact: true,
                  onTap: () {},
                ),
                const SizedBox(width: 4),
                EditorialGhostAction(
                  key: const Key('ghost.iconOnly'),
                  icon: LucideIcons.x,
                  label: '',
                  semanticLabel: '关闭',
                  compact: true,
                  onTap: () {},
                ),
                const SizedBox(width: 4),
                EditorialSnoozeMenu(
                  triggerKey: const Key('ghost.snooze'),
                  compact: true,
                  onSnooze: (_) {},
                ),
              ],
            ),
          ),
        );

        _expectMinTarget(
          tester,
          find.byKey(const Key('ghost.default')),
          'EditorialGhostAction(default)',
        );
        _expectMinTarget(
          tester,
          find.byKey(const Key('ghost.compact')),
          'EditorialGhostAction(compact)',
        );
        _expectMinTarget(
          tester,
          find.byKey(const Key('ghost.iconOnly')),
          'EditorialGhostAction(iconOnly)',
        );
        _expectMinTarget(
          tester,
          find.byKey(const Key('ghost.snooze')),
          'EditorialSnoozeMenu trigger',
        );
      },
    );
  });

  group('Chip & graph controls minimum target sizes', () {
    testWidgets('PlanMetadataStrip _watchChip cancel controls are >= 24x24', (
      tester,
    ) async {
      const plan = PlanDetailView(
        id: 7,
        slug: 'watch-plan',
        title: 'Watch Plan',
        summary: 'Summary',
        bodyMarkdown: '# Watch Plan',
        status: PlanStatus.executing,
        project: 'demo',
      );
      const gov = GovernanceState(
        watches: [
          ExternalWatchView(
            id: 'w-1',
            ownerKind: 'plan',
            ownerId: '7',
            integrationId: 'gh',
            mode: 'mcp_poll',
            label: 'PR #42',
            status: 'active',
            canCancel: true,
          ),
        ],
        wakeups: [
          ScheduledWakeupView(
            id: 'wu-1',
            ownerKind: 'plan',
            ownerId: '7',
            wakeKey: 'ci-check',
            about: 'Check CI',
            wakeAt: 1700000000000,
            status: 'pending',
            canCancel: true,
          ),
        ],
      );

      await tester.pumpWidget(
        _wrapTestApp(
          SizedBox(
            width: 360,
            height: 600,
            child: PlanMetadataStrip(plan: plan, gov: gov),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _expectMinTarget(
        tester,
        find.byKey(const Key('plans.detail.copyMention')),
        'PlanMetadataStrip copyMention',
      );

      _expectMinTarget(
        tester,
        find.byKey(const Key('plans.detail.cancelWatch.w-1')),
        '_watchChip cancel watch',
      );
      _expectMinTarget(
        tester,
        find.byKey(const Key('plans.detail.cancelWakeup.wu-1')),
        '_watchChip cancel wakeup',
      );
    });

    testWidgets('ComposerContextChips _ContextChip remove button is >= 24x24', (
      tester,
    ) async {
      var removed = false;
      await tester.pumpWidget(
        _wrapTestApp(
          ComposerContextChips(
            mentions: const ComposerContextMentions(
              projects: ['demo'],
              files: ['lib/main.dart'],
            ),
            onRemove: (_, _) => removed = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final removeIcons = find.descendant(
        of: find.byType(ComposerContextChips),
        matching: find.byIcon(LucideIcons.x),
      );
      expect(removeIcons, findsNWidgets(2));

      for (var i = 0; i < 2; i++) {
        final detector = find
            .ancestor(
              of: removeIcons.at(i),
              matching: find.byType(GestureDetector),
            )
            .first;
        _expectMinTarget(tester, detector, '_ContextChip remove #$i');
      }

      final firstDetector = find
          .ancestor(
            of: removeIcons.first,
            matching: find.byType(GestureDetector),
          )
          .first;
      await tester.tap(firstDetector);
      await tester.pumpAndSettle();
      expect(removed, isTrue);
    });

    testWidgets(
      'PlanStepsGraphView zoom controls are >= 24x24 and non-overlapping',
      (tester) async {
        const steps = [
          PlanStepView(
            id: 1,
            stepKey: 'S1',
            order: 0,
            title: 'Step 1',
            description: 'First',
            role: 'coder',
          ),
          PlanStepView(
            id: 2,
            stepKey: 'S2',
            order: 1,
            title: 'Step 2',
            description: 'Second',
            role: 'coder',
            dependsOn: ['S1'],
          ),
        ];

        await tester.pumpWidget(
          _wrapTestApp(
            const SizedBox(
              width: 800,
              height: 480,
              child: PlanStepsGraphView(steps: steps, fillAvailableSpace: true),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final keys = <String>[
          'plans.detail.stepsGraph.zoomOut',
          'plans.detail.stepsGraph.zoomReset',
          'plans.detail.stepsGraph.zoomIn',
          'plans.detail.stepsGraph.zoomFit',
        ];
        final rects = <String, Rect>{};
        for (final k in keys) {
          final finder = find.byKey(Key(k));
          _expectMinTarget(tester, finder, k);
          rects[k] = tester.getRect(finder);
        }

        for (var i = 0; i < keys.length; i++) {
          for (var j = i + 1; j < keys.length; j++) {
            _expectNonOverlapping(
              rects[keys[i]]!,
              rects[keys[j]]!,
              keys[i],
              keys[j],
            );
          }
        }
      },
    );
  });

  group('Shell controls minimum target sizes', () {
    testWidgets(
      'sidebar expandToggle & switcher clear, composer clearScopePill & imageRemove, dock tab close, and terminal toolbar buttons are >= 24x24',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'demo',
              kind: 'local',
              path: '/tmp/demo',
              ownerRole: 'coder',
            ),
          ],
        );
        fake.currentPlans = const [
          PlanDetailView(
            id: 1,
            slug: 'plan-1',
            title: 'Plan 1',
            summary: 'Summary',
            status: PlanStatus.pendingReview,
            project: 'demo',
          ),
        ];

        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        final pngBytes = base64Decode(_kTinyPngBase64);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.getData') {
                return <String, dynamic>{'text': ''};
              }
              return null;
            });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(NativePasteboardImages.channel, (
              call,
            ) async {
              if (call.method == 'readImages') {
                return <dynamic>[
                  <String, dynamic>{'bytes': pngBytes, 'mimeType': 'image/png'},
                ];
              }
              return null;
            });
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(NativePasteboardImages.channel, null);
        });

        final ctx = await _pumpConnectedShell(
          tester,
          fake: fake,
          selectedProjectScope: 'demo',
        );

        // 1. Left sidebar controls: expandToggle.
        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.nav.plans.expandToggle')),
          'shell.nav.plans.expandToggle',
        );
        expect(
          find.byKey(const Key('shell.header.projectScope.clear')),
          findsNothing,
        );

        // 2. Composer controls: clearScopePill removed; verify composerImageRemove.
        expect(
          find.byKey(const Key('shell.composer.clearScopePill')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('shell.composerField')));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();

        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.composerImageRemove.0')),
          'shell.composerImageRemove.0',
        );

        // Restore platform override before opening terminal tab.
        debugDefaultTargetPlatformOverride = null;

        // 3. Right dock close button + terminal clear & restart buttons.
        final termTab = ctx.dock.openTerminalTab(cwd: '/tmp/demo');
        expect(termTab, isNotNull);
        ctx.layout.openInspector(sizeClass: WindowSizeClass.expanded);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        _expectMinTarget(
          tester,
          find.byKey(Key('shell.rightDock.close.${termTab!.id}')),
          'shell.rightDock.close.${termTab.id}',
        );

        final clearFinder = find.byKey(const Key('shell.terminal.clearButton'));
        final restartFinder = find.byKey(
          const Key('shell.terminal.restartButton'),
        );
        _expectMinTarget(tester, clearFinder, 'shell.terminal.clearButton');
        _expectMinTarget(tester, restartFinder, 'shell.terminal.restartButton');
        _expectNonOverlapping(
          tester.getRect(clearFinder),
          tester.getRect(restartFinder),
          'shell.terminal.clearButton',
          'shell.terminal.restartButton',
        );
      },
    );
  });

  group('CompactInteractiveChip primitive', () {
    testWidgets(
      'enforces 24x24 hit target, captures corner taps, and activates via keyboard',
      (tester) async {
        var taps = 0;
        final focusNode = FocusNode();
        addTearDown(focusNode.dispose);

        await tester.pumpWidget(
          _wrapTestApp(
            CompactInteractiveChip(
              key: const Key('compact.chip'),
              focusNode: focusNode,
              semanticLabel: 'Compact chip',
              onTap: () => taps++,
              child: const SizedBox(
                key: Key('compact.inner'),
                width: 12,
                height: 12,
              ),
            ),
          ),
        );

        final outerRect = tester.getRect(find.byKey(const Key('compact.chip')));
        final innerRect = tester.getRect(
          find.byKey(const Key('compact.inner')),
        );
        expect(outerRect.width, greaterThanOrEqualTo(24.0));
        expect(outerRect.height, greaterThanOrEqualTo(24.0));
        expect(innerRect.center, outerRect.center);

        await tester.tapAt(outerRect.topLeft + const Offset(2, 2));
        expect(taps, 1);

        focusNode.requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(taps, 2);
      },
    );
  });

  group('Remediated 24x24 controls across core & feature widgets', () {
    testWidgets(
      'ConversationMinimap turn dots are >= 24x24 and non-overlapping',
      (tester) async {
        await tester.pumpWidget(
          _wrapTestApp(
            ConversationMinimap(
              turns: [
                MinimapTurn(
                  id: 't1',
                  targetId: 'msg:1',
                  entryIndex: 0,
                  totalEntries: 3,
                  turnNumber: 1,
                  totalTurns: 3,
                  promptPreview: 'First turn',
                  onTap: () {},
                ),
                MinimapTurn(
                  id: 't2',
                  targetId: 'msg:2',
                  entryIndex: 1,
                  totalEntries: 3,
                  turnNumber: 2,
                  totalTurns: 3,
                  promptPreview: 'Second turn',
                  onTap: () {},
                ),
                MinimapTurn(
                  id: 't3',
                  targetId: 'msg:3',
                  entryIndex: 2,
                  totalEntries: 3,
                  turnNumber: 3,
                  totalTurns: 3,
                  promptPreview: 'Third turn',
                  onTap: () {},
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        final keys = [
          'shell.conversation.minimap.t1',
          'shell.conversation.minimap.t2',
          'shell.conversation.minimap.t3',
        ];
        final rects = <Rect>[];
        for (final k in keys) {
          final finder = find.byKey(Key(k));
          final rect = tester.getRect(finder);
          expect(
            rect.width,
            greaterThanOrEqualTo(AppVisualTokens.minTargetSize),
          );
          expect(
            rect.height,
            greaterThanOrEqualTo(AppVisualTokens.minTargetSize),
          );
          rects.add(rect);
        }
        for (var i = 0; i < rects.length - 1; i++) {
          _expectNonOverlapping(rects[i], rects[i + 1], keys[i], keys[i + 1]);
        }

        // Long conversation (> 420px rail height) keeps every rendered tick at
        // >= 24x24px with zero overlap via virtualized rail scrolling.
        await tester.pumpWidget(
          _wrapTestApp(
            ConversationMinimap(
              turns: [
                for (var i = 0; i < 40; i++)
                  MinimapTurn(
                    id: 'long-$i',
                    targetId: 'msg:$i',
                    entryIndex: i,
                    totalEntries: 40,
                    turnNumber: i + 1,
                    totalTurns: 40,
                    promptPreview: 'Long turn $i',
                    onTap: () {},
                  ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        final longTicks = find.descendant(
          of: find.byKey(const Key('shell.conversation.minimap')),
          matching: find.byType(FocusableInteractiveControl),
        );
        final longRects = <Rect>[];
        for (var i = 0; i < longTicks.evaluate().length; i++) {
          final r = tester.getRect(longTicks.at(i));
          expect(r.width, greaterThanOrEqualTo(AppVisualTokens.minTargetSize));
          expect(r.height, greaterThanOrEqualTo(AppVisualTokens.minTargetSize));
          longRects.add(r);
        }
        longRects.sort((a, b) => a.top.compareTo(b.top));
        for (var i = 0; i < longRects.length - 1; i++) {
          _expectNonOverlapping(
            longRects[i],
            longRects[i + 1],
            'longTick[$i]',
            'longTick[${i + 1}]',
          );
        }
      },
    );

    testWidgets(
      'LazyConversationList virtual scrollbar is >= 24px wide, supports single-pointer track tap-to-scroll, loads older history near top, and retains vertical drag',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        ChatPaginationAnchor? anchor;
        var loadMoreCount = 0;
        final items = List<int>.generate(30, (i) => i);

        await tester.pumpWidget(
          _wrapTestApp(
            SizedBox(
              width: 500,
              height: 400,
              child: LazyConversationList<int>(
                listKey: const Key('test.lazy.list'),
                slotId: 'test-slot',
                scrollController: controller,
                onUserScroll: (_) => false,
                items: items,
                sortKeyOf: (i) => i,
                itemBuilder: (_, item, _) => SizedBox(
                  height: 80,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Item $item'),
                  ),
                ),
                topHeader: const SizedBox.shrink(),
                hasMore: true,
                loadingMore: false,
                onLoadMore: () => loadMoreCount++,
                canTriggerLoadMore: () => true,
                readAnchor: () => anchor,
                writeAnchor: (next) => anchor = next,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollbarFinder = find.byKey(
          const ValueKey<String>('conversation.scrollbar.test-slot'),
        );
        expect(scrollbarFinder, findsOneWidget);
        final trackRect = tester.getRect(scrollbarFinder);
        expect(
          trackRect.width,
          greaterThanOrEqualTo(AppVisualTokens.minTargetSize),
        );

        // Initially at bottom (pixels == 0 in reverse list).
        expect(controller.offset, closeTo(0.0, 1.0));

        // 1. Single-pointer tap near the top of the track scrolls upward and
        // triggers onLoadMore when landing near the top.
        await tester.tapAt(Offset(trackRect.center.dx, trackRect.top + 8));
        await tester.pump();
        expect(controller.offset, greaterThan(1000.0));
        expect(loadMoreCount, greaterThanOrEqualTo(1));

        // 2. Single-pointer tap near the bottom of the track scrolls back down.
        final beforeDownTap = controller.offset;
        await tester.tapAt(Offset(trackRect.center.dx, trackRect.bottom - 8));
        await tester.pump();
        expect(controller.offset, lessThan(beforeDownTap - 500.0));

        // 3. Vertical drag upward on the scrollbar track still scrolls up.
        final beforeDrag = controller.offset;
        await tester.dragFrom(
          Offset(trackRect.center.dx, trackRect.bottom - 20),
          const Offset(0, -140),
        );
        await tester.pump();
        expect(controller.offset, greaterThan(beforeDrag + 100.0));

        // Let the auto-hide timer settle so no pending timer remains.
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
      },
    );

    testWidgets('ChildReportReceiptTile open-ticket icon button is >= 24x24', (
      tester,
    ) async {
      const item = ConversationItemView(
        id: 42,
        speaker: 'agent',
        author: 'coder',
        role: 'coder',
        ticketId: 'T-1',
        text: 'Done implementing changes.',
        at: 1700000000000,
      );
      await tester.pumpWidget(
        _wrapTestApp(
          SizedBox(
            width: 480,
            child: ChildReportReceiptTile(
              item: item,
              stepKey: 'S1',
              stepTitle: 'Implement feature',
              onOpenTicket: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _expectMinTarget(
        tester,
        find.byKey(const Key('plans.detail.conversation.ticketChip.42')),
        'ChildReportReceiptTile open-ticket button',
      );
    });

    testWidgets(
      'StructuredSearchBar clear, filter toggle, popover clear-all, and chip edit/remove are >= 24x24 and non-overlapping',
      (tester) async {
        final schema = StructuredSearchSchema(
          qualifiers: const [
            StructuredQualifierSpec(
              key: 'status',
              label: '状态',
              description: '按状态筛选',
            ),
          ],
        );

        var query = 'status:open ';
        await tester.pumpWidget(
          _wrapTestApp(
            SizedBox(
              width: 480,
              child: StatefulBuilder(
                builder: (context, setState) => StructuredSearchBar(
                  query: query,
                  schema: schema,
                  facets: const StructuredSearchFacets(
                    byKey: {
                      'status': [
                        StructuredFacetValue(
                          value: 'open',
                          label: '进行中',
                          count: 3,
                        ),
                        StructuredFacetValue(
                          value: 'closed',
                          label: '已关闭',
                          count: 1,
                        ),
                      ],
                    },
                  ),
                  fieldKey: const Key('search.field'),
                  clearButtonKey: const Key('search.clear'),
                  filterToggleKey: const Key('search.filter'),
                  chipKeyPrefix: 'search.chip',
                  onQueryChanged: (next) => setState(() => query = next),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final clearFinder = find.byKey(const Key('search.clear'));
        final filterFinder = find.byKey(const Key('search.filter'));
        _expectMinTarget(tester, clearFinder, 'StructuredSearchBar clear');
        _expectMinTarget(
          tester,
          filterFinder,
          'StructuredSearchBar filterToggle',
        );
        _expectNonOverlapping(
          tester.getRect(clearFinder),
          tester.getRect(filterFinder),
          'search.clear',
          'search.filter',
        );

        final chipEditFinder = find.byKey(
          const Key('search.chip.status:open.edit'),
        );
        final chipRemoveFinder = find.byKey(
          const Key('search.chip.status:open.remove'),
        );
        _expectMinTarget(
          tester,
          chipEditFinder,
          'StructuredSearchBar chip edit',
        );
        _expectMinTarget(
          tester,
          chipRemoveFinder,
          'StructuredSearchBar chip remove',
        );
        _expectNonOverlapping(
          tester.getRect(chipEditFinder),
          tester.getRect(chipRemoveFinder),
          'search.chip.status:open.edit',
          'search.chip.status:open.remove',
        );
        // Inner hover containers must fill the full >= 24px height of the
        // outer capsule without leaving empty top/bottom bands.
        final editInnerContainer = find
            .descendant(of: chipEditFinder, matching: find.byType(Container))
            .first;
        final removeInnerContainer = find
            .descendant(of: chipRemoveFinder, matching: find.byType(Container))
            .first;
        expect(
          tester.getSize(editInnerContainer).height,
          greaterThanOrEqualTo(AppVisualTokens.minTargetSize),
          reason: 'StructuredSearchBar chip edit inner Container height < 24',
        );
        expect(
          tester.getSize(removeInnerContainer).height,
          greaterThanOrEqualTo(AppVisualTokens.minTargetSize),
          reason: 'StructuredSearchBar chip remove inner Container height < 24',
        );

        // Open filter popover and verify popover clear-all link.
        await tester.tap(filterFinder);
        await tester.pumpAndSettle();
        _expectMinTarget(
          tester,
          find.byKey(const Key('structuredSearch.popoverClearAll')),
          'StructuredSearchBar popover clear-all',
        );
      },
    );

    testWidgets(
      'MermaidCodeBlock fullscreen zoom buttons are >= 24x24 and non-overlapping',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          _wrapTestApp(
            const SizedBox(
              width: 600,
              child: MermaidCodeBlock(
                source: 'graph TD\n  A[Start] --> B[End]',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('markdown.mermaid.expand')));
        await tester.pumpAndSettle();

        final keys = [
          'markdown.mermaid.fullscreen.zoomOut',
          'markdown.mermaid.fullscreen.zoomReset',
          'markdown.mermaid.fullscreen.zoomIn',
          'markdown.mermaid.fullscreen.zoomFit',
        ];
        final rects = <String, Rect>{};
        for (final k in keys) {
          final finder = find.byKey(Key(k));
          _expectMinTarget(tester, finder, k);
          rects[k] = tester.getRect(finder);
        }
        for (var i = 0; i < keys.length; i++) {
          for (var j = i + 1; j < keys.length; j++) {
            _expectNonOverlapping(
              rects[keys[i]]!,
              rects[keys[j]]!,
              keys[i],
              keys[j],
            );
          }
        }
      },
    );

    testWidgets('ActivePlansComposerStrip overflow link is >= 24x24', (
      tester,
    ) async {
      final plans = [
        for (var i = 1; i <= 5; i++)
          PlanDetailView(
            id: i,
            slug: 'plan-$i',
            title: 'Plan $i',
            summary: 'Summary $i',
            status: PlanStatus.executing,
            project: 'demo',
          ),
      ];
      await tester.pumpWidget(
        _wrapTestApp(
          SizedBox(
            width: 640,
            child: ActivePlansComposerStrip(
              plans: PlansState(plans: plans),
              onCitePlan: (_) {},
              onOpenPlan: (_) {},
              onOpenAllPlans: () {},
              onAcceptPlan: (_) {},
              onExecutePlan: (_) {},
              onStartBacklog: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _expectMinTarget(
        tester,
        find.byKey(const Key('shell.composer.activePlans.more')),
        'ActivePlansComposerStrip more link',
      );
    });

    testWidgets(
      'DirectoryPickerDialog breadcrumbs are >= 24x24 and non-overlapping',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          _wrapTestApp(
            Builder(
              builder: (context) => SaButton.custom(
                onPressed: () {
                  showDirectoryPickerDialog(
                    context: context,
                    initialPath: '/Users/alice/workspace/superagent',
                    listDirectories: ({path, showHidden = false}) async =>
                        const DirectoryListingView(
                          path: '/Users/alice/workspace/superagent',
                          home: '/Users/alice',
                          parent: '/Users/alice/workspace',
                          entries: [],
                        ),
                  );
                },
                child: const Text('Open Picker'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Picker'));
        await tester.pumpAndSettle();

        final b0 = find.byKey(const Key('shell.dirPicker.breadcrumb.0'));
        final b1 = find.byKey(const Key('shell.dirPicker.breadcrumb.1'));
        final b2 = find.byKey(const Key('shell.dirPicker.breadcrumb.2'));
        _expectMinTarget(tester, b0, 'dirPicker breadcrumb 0');
        _expectMinTarget(tester, b1, 'dirPicker breadcrumb 1');
        _expectMinTarget(tester, b2, 'dirPicker breadcrumb 2');
        _expectNonOverlapping(
          tester.getRect(b0),
          tester.getRect(b1),
          'breadcrumb.0',
          'breadcrumb.1',
        );
        _expectNonOverlapping(
          tester.getRect(b1),
          tester.getRect(b2),
          'breadcrumb.1',
          'breadcrumb.2',
        );
      },
    );

    testWidgets('MainSessionProgressView settled toggle is >= 24x24', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapTestApp(
          SizedBox(
            width: 480,
            child: MainSessionProgressView(
              scopeKey: 'turn-1',
              live: false,
              hasFinalReply: true,
              emptyLiveLabel: 'working',
              activities: const [
                TicketActivity(
                  id: 1,
                  assignmentId: 'a1',
                  kind: 'tool_use',
                  text: 'read_file',
                  at: 1700000000000,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _expectMinTarget(
        tester,
        find.byKey(const Key('shell.routerProgress.toggle.turn-1')),
        'MainSessionProgressView toggle',
      );
    });

    testWidgets(
      'InlineQuestionCard rememberToggle and rememberScope chips are >= 24x24 and non-overlapping',
      (tester) async {
        const card = QuestionCardMeta(
          questionId: 'Q-1',
          callerKind: 'role',
          role: 'coder',
          ticketId: 'T-1',
          title: 'Choose direction',
          status: 'pending',
          questions: [
            QuestionItemMeta(
              id: 'q1',
              prompt: 'Proceed?',
              options: [QuestionOptionMeta(key: 'A', label: 'Yes')],
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapTestApp(
            const SizedBox(width: 520, child: InlineQuestionCard(card: card)),
          ),
        );
        await tester.pumpAndSettle();

        final toggleFinder = find.byKey(
          const Key('shell.questionCard.rememberToggle.Q-1'),
        );
        _expectMinTarget(tester, toggleFinder, 'rememberToggle');

        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();

        final roleScope = find.byKey(
          const Key('shell.questionCard.rememberScope.Q-1.role'),
        );
        final globalScope = find.byKey(
          const Key('shell.questionCard.rememberScope.Q-1.global'),
        );
        _expectMinTarget(tester, roleScope, 'rememberScope.role');
        _expectMinTarget(tester, globalScope, 'rememberScope.global');
        _expectNonOverlapping(
          tester.getRect(toggleFinder),
          tester.getRect(roleScope),
          'rememberToggle',
          'rememberScope.role',
        );
        _expectNonOverlapping(
          tester.getRect(roleScope),
          tester.getRect(globalScope),
          'rememberScope.role',
          'rememberScope.global',
        );
      },
    );

    testWidgets(
      'TicketExecutionView _ModePill and WorkerStreamTab _StreamChip are >= 24x24 and non-overlapping',
      (tester) async {
        const ticket = TicketSummary(
          id: 'T-1',
          shortName: 'T-1',
          title: 'Test ticket',
          role: 'coder',
          phase: TicketPhase.working,
          createdAt: 1700000000000,
          updatedAt: 1700000000000,
        );
        const detail = TicketDetailState(
          openTicketId: 'T-1',
          activity: [
            TicketActivity(
              id: 1,
              assignmentId: 'a1',
              kind: 'tool_use',
              text: 'run_tests',
              at: 1700000000000,
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapTestApp(
            const SizedBox(
              width: 720,
              height: 520,
              child: TicketExecutionView(
                ticket: ticket,
                detail: detail,
                gov: GovernanceState(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final modeKeys = [
          'shell.execution.mode.live',
          'shell.execution.mode.raw',
          'shell.execution.mode.diagnostics',
        ];
        final modeRects = <Rect>[];
        for (final k in modeKeys) {
          final f = find.byKey(Key(k));
          _expectMinTarget(tester, f, k);
          modeRects.add(tester.getRect(f));
        }
        for (var i = 0; i < modeRects.length - 1; i++) {
          _expectNonOverlapping(
            modeRects[i],
            modeRects[i + 1],
            modeKeys[i],
            modeKeys[i + 1],
          );
        }

        final filterAll = find.byKey(const Key('shell.execution.filter.all'));
        final filterKey = find.byKey(const Key('shell.execution.filter.key'));
        _expectMinTarget(tester, filterAll, 'shell.execution.filter.all');
        _expectMinTarget(tester, filterKey, 'shell.execution.filter.key');
        _expectNonOverlapping(
          tester.getRect(filterAll),
          tester.getRect(filterKey),
          'shell.execution.filter.all',
          'shell.execution.filter.key',
        );

        // Verify WorkerStreamTab _StreamChip filter pills.
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final storage = ConnectionStorage(prefs);
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final boardCubit = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
        );
        addTearDown(() {
          detailBloc.close();
          boardCubit.close();
          conn.close();
        });
        const streamDetail = TicketDetailState(
          openTicketId: 'T-1',
          trace: [
            TraceEntryView(
              seq: 1,
              kind: 'assignment.started',
              at: 1700000000000,
              assignmentId: 'a1',
              data: {'assignmentId': 'a1', 'role': 'coder'},
            ),
          ],
          runStreams: {'a1': RunStreamState(assignmentId: 'a1', running: true)},
        );
        await tester.pumpWidget(
          BlocProvider<TicketDetailBloc>.value(
            value: detailBloc,
            child: _wrapTestApp(
              const SizedBox(
                width: 720,
                height: 520,
                child: WorkerStreamTab(ticket: ticket, detail: streamDetail),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final streamKeys = [
          'shell.execution.stream.filter.all',
          'shell.execution.stream.filter.tool',
          'shell.execution.stream.filter.text',
          'shell.execution.stream.filter.thinking',
          'shell.execution.stream.filter.stderr',
        ];
        final streamRects = <Rect>[];
        for (final k in streamKeys) {
          final f = find.byKey(Key(k));
          _expectMinTarget(tester, f, k);
          streamRects.add(tester.getRect(f));
        }
        for (var i = 0; i < streamRects.length - 1; i++) {
          _expectNonOverlapping(
            streamRects[i],
            streamRects[i + 1],
            streamKeys[i],
            streamKeys[i + 1],
          );
        }
      },
    );

    testWidgets(
      'TicketListTile plan chip and PlanConversationTab ticketChip are >= 24x24',
      (tester) async {
        const plan = PlanDetailView(
          id: 9,
          slug: 'alpha-plan',
          title: 'Alpha Plan',
          summary: 'Summary',
          status: PlanStatus.executing,
          project: 'demo',
        );
        const ticket = TicketSummary(
          id: 'T-9',
          shortName: 'T-9',
          title: 'Alpha task',
          role: 'coder',
          planId: 9,
          phase: TicketPhase.working,
          createdAt: 1700000000000,
          updatedAt: 1700000000000,
        );

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final storage = ConnectionStorage(prefs);
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'demo',
              kind: 'local',
              path: '/tmp/demo',
              ownerRole: 'coder',
            ),
          ],
        )..currentPlans = const [plan];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final plansBloc = PlansBloc(connection: conn);
        final boardCubit = TicketBoardCubit(connection: conn);
        final layoutCubit = ShellLayoutCubit(storage: storage);
        final govBloc = GovernanceBloc(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: conn,
          board: boardCubit,
          detail: detailBloc,
        );
        addTearDown(() {
          detailBloc.close();
          mainSessionBloc.close();
          govBloc.close();
          layoutCubit.close();
          boardCubit.close();
          plansBloc.close();
          conn.close();
        });
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<GovernanceBloc>.value(value: govBloc),
              BlocProvider<MainSessionBloc>.value(value: mainSessionBloc),
              BlocProvider<PlansBloc>.value(value: plansBloc),
              BlocProvider<TicketBoardCubit>.value(value: boardCubit),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
            ],
            child: _wrapTestApp(
              SizedBox(
                width: 420,
                child: TicketListTile(
                  ticket: ticket,
                  selected: false,
                  onTap: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.ticketTile.plan.T-9')),
          'TicketListTile plan chip',
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<GovernanceBloc>.value(value: govBloc),
              BlocProvider<MainSessionBloc>.value(value: mainSessionBloc),
              BlocProvider<PlansBloc>.value(value: plansBloc),
              BlocProvider<TicketBoardCubit>.value(value: boardCubit),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
            ],
            child: _wrapTestApp(
              SizedBox(
                width: 640,
                height: 600,
                child: PlanConversationTab(
                  plan: plan,
                  gov: const GovernanceState(),
                  items: const [
                    ConversationItemView(
                      id: 10,
                      speaker: 'agent',
                      author: 'coder',
                      role: 'coder',
                      ticketId: 'T-9',
                      text: 'Updated implementation.',
                      at: 1700000000000,
                    ),
                  ],
                  loading: false,
                  sending: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        _expectMinTarget(
          tester,
          find.byKey(const Key('plans.detail.conversation.ticketChip.10')),
          'PlanConversationTab ticketChip',
        );
      },
    );

    testWidgets(
      'Shell resize handles, header pills/toggles, composer scope pill & reply quote, and file browser controls are >= 24x24 and non-overlapping',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'demo',
              kind: 'local',
              path: '/tmp/demo',
              ownerRole: 'coder',
            ),
            ProjectView(
              name: 'other',
              kind: 'local',
              path: '/tmp/other',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-other',
              shortName: 'T-other',
              title: 'Needs decision in other project',
              project: 'other',
              role: 'coder',
              phase: TicketPhase.personAnswer,
              createdAt: 1700000000000,
              updatedAt: 1700000000000,
            ),
          ],
          initialConversation: [
            for (var turn = 1; turn <= 14; turn++) ...[
              ConversationItemView(
                id: turn * 2 - 1,
                speaker: 'person',
                author: 'alice',
                text: 'Turn $turn prompt for minimap check',
                at: 1700000000000 + turn * 60000,
              ),
              ConversationItemView(
                id: turn * 2,
                speaker: 'router',
                author: 'router',
                text:
                    'Turn $turn response with details for scrollbar verification',
                at: 1700000030000 + turn * 60000,
              ),
            ],
          ],
        );

        final ctx = await _pumpConnectedShell(
          tester,
          fake: fake,
          selectedProjectScope: 'demo',
        );
        ctx.layout.setConversationMinimapEnabled(true);
        await tester.pumpAndSettle();

        // 1. Center stage header controls: filterAll, filterNeedsAttention, quietModeToggle.
        expect(
          find.byKey(const Key('shell.header.hiddenProjectAttentionBadge')),
          findsNothing,
        );
        final filterAll = find.byKey(const Key('shell.header.filterAll'));
        final filterNeeds = find.byKey(
          const Key('shell.header.filterNeedsAttention'),
        );
        final quietToggle = find.byKey(
          const Key('shell.header.quietModeToggle'),
        );
        _expectMinTarget(tester, filterAll, 'filterAll');
        _expectMinTarget(tester, filterNeeds, 'filterNeedsAttention');
        _expectMinTarget(tester, quietToggle, 'quietModeToggle');
        _expectNonOverlapping(
          tester.getRect(filterAll),
          tester.getRect(filterNeeds),
          'filterAll',
          'filterNeedsAttention',
        );
        _expectNonOverlapping(
          tester.getRect(filterNeeds),
          tester.getRect(quietToggle),
          'filterNeedsAttention',
          'quietModeToggle',
        );
        // Inner pill containers must fill the >= 24px track height without
        // leaving empty top/bottom bands inside the outer pill track.
        for (final entry in [
          ('filterAll', filterAll),
          ('filterNeedsAttention', filterNeeds),
        ]) {
          final innerContainer = find
              .descendant(of: entry.$2, matching: find.byType(Container))
              .first;
          expect(
            tester.getSize(innerContainer).height,
            greaterThanOrEqualTo(AppVisualTokens.minTargetSize),
            reason: '${entry.$1} inner Container height < 24',
          );
        }

        // 2. Composer projectScopePill + clearScopePill removed.
        expect(
          find.byKey(const Key('shell.composer.projectScopePill')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.composer.clearScopePill')),
          findsNothing,
        );

        final composer = tester.widget<WorkbenchComposer>(
          find.byType(WorkbenchComposer),
        );
        composer.controller.selectReplyTarget(
          const ComposerReplyTarget(
            conversationId: 100,
            author: 'coder',
            preview: 'Previous message preview',
            ticketId: 'T-other',
            defaultFork: false,
            isFork: false,
            jumpTargetId: 'msg:100',
          ),
        );
        await tester.pumpAndSettle();
        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.composerReplyQuote')),
          'composerReplyQuote',
        );

        // 3. Left & right pane resize handles (>= 24px wide + drag test).
        ctx.board.projectScopeChanged(null);
        fake.onListFsEntries = (path, showHidden) => FsListingView(
          path: path,
          home: '/Users/alice',
          parent: path == '/tmp/demo/sub' ? '/tmp/demo' : '/tmp',
          entries: const [],
        );
        ctx.dock.openContextTab();
        ctx.dock.openFilesTab(rootPath: '/tmp/demo/sub', projectName: 'demo');
        ctx.layout.openInspector(sizeClass: WindowSizeClass.expanded);
        await tester.pumpAndSettle();

        final leftHandle = find.byKey(const Key('shell.leftResizeHandle'));
        final rightHandle = find.byKey(const Key('shell.rightResizeHandle'));
        _expectMinTarget(tester, leftHandle, 'shell.leftResizeHandle');
        _expectMinTarget(tester, rightHandle, 'shell.rightResizeHandle');

        // Hovering either resize handle must keep the visual hairline at 2px
        // centered inside the 24px pointer hit strip rather than stretching it.
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        addTearDown(() {
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic;
        });
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        for (final entry in [
          (handle: leftHandle, prefix: 'shell.leftResizeHandle'),
          (handle: rightHandle, prefix: 'shell.rightResizeHandle'),
        ]) {
          final restingRect = tester.getRect(
            find.byKey(Key('${entry.prefix}.indicator')),
          );
          expect(restingRect.width, 0.0);
          await mouse.moveTo(tester.getCenter(entry.handle));
          await tester.pumpAndSettle();
          final handleRect = tester.getRect(entry.handle);
          final indicatorRect = tester.getRect(
            find.byKey(Key('${entry.prefix}.indicator')),
          );
          expect(
            indicatorRect.width,
            2.0,
            reason:
                '${entry.prefix}.indicator should stay a 2px hairline on hover',
          );
          expect(
            indicatorRect.center.dx,
            closeTo(handleRect.center.dx, 0.5),
            reason:
                '${entry.prefix}.indicator should stay centered inside ${entry.prefix}',
          );
        }
        await mouse.moveTo(Offset.zero);
        await tester.pumpAndSettle();

        final rightHandleRect = tester.getRect(rightHandle);
        final contextTab = find.byKey(const Key('shell.rightDock.tab.context'));
        expect(contextTab, findsOneWidget);
        final contextTabRect = tester.getRect(contextTab);
        _expectNonOverlapping(
          rightHandleRect,
          contextTabRect,
          'shell.rightResizeHandle',
          'shell.rightDock.tab.context',
        );
        // Verify horizontal clearance as well (defends against tall tab bars
        // under larger text scale factors).
        expect(
          contextTabRect.left,
          greaterThanOrEqualTo(rightHandleRect.right),
          reason:
              'shell.rightDock.tab.context left (${contextTabRect.left}) should clear shell.rightResizeHandle right (${rightHandleRect.right})',
        );

        // ConversationMinimap, _VirtualConversationScrollbar, and
        // shell.rightResizeHandle must never overlap each other.
        final minimapFinder = find.byKey(
          const Key('shell.conversation.minimap'),
        );
        expect(minimapFinder, findsOneWidget);
        final minimapRect = tester.getRect(minimapFinder);
        _expectNonOverlapping(
          rightHandleRect,
          minimapRect,
          'shell.rightResizeHandle',
          'shell.conversation.minimap',
        );

        final routerScrollbarFinder = find.byKey(
          const ValueKey<String>('conversation.scrollbar.shell.scroll.router'),
        );
        expect(routerScrollbarFinder, findsOneWidget);
        final routerScrollbarRect = tester.getRect(routerScrollbarFinder);
        expect(
          routerScrollbarRect.width,
          greaterThanOrEqualTo(AppVisualTokens.minTargetSize),
        );
        _expectNonOverlapping(
          rightHandleRect,
          routerScrollbarRect,
          'shell.rightResizeHandle',
          'conversation.scrollbar.router',
        );
        _expectNonOverlapping(
          routerScrollbarRect,
          minimapRect,
          'conversation.scrollbar.router',
          'shell.conversation.minimap',
        );

        // FileBrowserTab leading controls must not overlap shell.rightResizeHandle.
        _expectNonOverlapping(
          rightHandleRect,
          tester.getRect(
            find.byKey(const Key('shell.fileBrowser.searchField')),
          ),
          'shell.rightResizeHandle',
          'shell.fileBrowser.searchField',
        );
        final initialBreadcrumbChip = find
            .descendant(
              of: find.byKey(const Key('shell.fileBrowser.breadcrumb')),
              matching: find.byType(CompactInteractiveChip),
            )
            .first;
        _expectNonOverlapping(
          rightHandleRect,
          tester.getRect(initialBreadcrumbChip),
          'shell.rightResizeHandle',
          'shell.fileBrowser.breadcrumb[0]',
        );

        // Tapping the left edge of the pinned Context tab must select the tab
        // and must NOT open the right resize handle's width menu.
        await tester.tapAt(contextTabRect.centerLeft + const Offset(3, 0));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightResizeHandle.reset')),
          findsNothing,
        );
        // Re-select the files tab so subsequent file-browser assertions run.
        final filesTab = ctx.dock.state.tabs.firstWhere(
          (t) => t.kind == RightPanelTabKind.files,
        );
        await tester.tap(find.byKey(Key('shell.rightDock.tab.${filesTab.id}')));
        await tester.pumpAndSettle();

        final initialSidebarWidth = ctx.layout.state.leftSidebarWidth;
        final leftRect = tester.getRect(leftHandle);
        // Drag starting near the outer edge of the 24px hit zone.
        await tester.dragFrom(
          leftRect.centerLeft + const Offset(2, 0),
          const Offset(60, 0),
        );
        await tester.pumpAndSettle();
        expect(
          ctx.layout.state.leftSidebarWidth,
          greaterThan(initialSidebarWidth),
        );

        // 4. File browser controls: toggleHidden, refresh, openTerminal, clearSearch, breadcrumbs, parentDir.
        final toggleHidden = find.byKey(
          const Key('shell.fileBrowser.toggleHidden'),
        );
        final refreshBtn = find.byKey(const Key('shell.fileBrowser.refresh'));
        final openTerminalBtn = find.byKey(
          const Key('shell.fileBrowser.openTerminal'),
        );
        _expectMinTarget(tester, toggleHidden, 'fileBrowser.toggleHidden');
        _expectMinTarget(tester, refreshBtn, 'fileBrowser.refresh');
        _expectMinTarget(tester, openTerminalBtn, 'fileBrowser.openTerminal');
        _expectNonOverlapping(
          tester.getRect(toggleHidden),
          tester.getRect(refreshBtn),
          'fileBrowser.toggleHidden',
          'fileBrowser.refresh',
        );
        _expectNonOverlapping(
          tester.getRect(refreshBtn),
          tester.getRect(openTerminalBtn),
          'fileBrowser.refresh',
          'fileBrowser.openTerminal',
        );

        await tester.enterText(
          find.byKey(const Key('shell.fileBrowser.searchField')),
          'main',
        );
        await tester.pumpAndSettle();
        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.fileBrowser.clearSearch')),
          'fileBrowser.clearSearch',
        );

        final breadcrumbRow = find.byKey(
          const Key('shell.fileBrowser.breadcrumb'),
        );
        final breadcrumbChips = find.descendant(
          of: breadcrumbRow,
          matching: find.byType(CompactInteractiveChip),
        );
        expect(breadcrumbChips, findsAtLeastNWidgets(2));
        final chipRects = <Rect>[];
        for (var i = 0; i < tester.widgetList(breadcrumbChips).length; i++) {
          _expectMinTarget(
            tester,
            breadcrumbChips.at(i),
            'fileBrowser breadcrumb #$i',
          );
          chipRects.add(tester.getRect(breadcrumbChips.at(i)));
        }
        for (var i = 0; i < chipRects.length - 1; i++) {
          _expectNonOverlapping(
            chipRects[i],
            chipRects[i + 1],
            'fileBrowser breadcrumb #$i',
            'fileBrowser breadcrumb #${i + 1}',
          );
        }
        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.fileBrowser.parentDir')),
          'fileBrowser.parentDir',
        );
      },
    );

    testWidgets(
      'BoardStage PR chips (.open, .diff, .copy) are >= 24x24, non-overlapping, and overflow-free in Kanban and List views',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'demo',
              kind: 'local',
              path: '/tmp/demo',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-pr',
              shortName: 'T-pr',
              title: 'Ticket with PR actions',
              project: 'demo',
              role: 'coder',
              phase: TicketPhase.working,
              follows: [
                FollowedLink(
                  url: 'https://github.com/50ways2sayhard/superagent/pull/42',
                  closed: false,
                ),
              ],
              createdAt: 1700000000000,
              updatedAt: 1700000000000,
            ),
          ],
        );

        final ctx = await _pumpConnectedShell(tester, fake: fake);
        ctx.layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();

        final kanbanOpen = find.byKey(const Key('shell.board.pr.T-pr.open'));
        final kanbanDiff = find.byKey(const Key('shell.board.pr.T-pr.diff'));
        final kanbanCopy = find.byKey(const Key('shell.board.pr.T-pr.copy'));
        _expectMinTarget(tester, kanbanOpen, 'board.pr.T-pr.open');
        _expectMinTarget(tester, kanbanDiff, 'board.pr.T-pr.diff');
        _expectMinTarget(tester, kanbanCopy, 'board.pr.T-pr.copy');
        expect(tester.widget(kanbanDiff), isA<AppIconButton>());
        expect(tester.widget(kanbanCopy), isA<AppIconButton>());
        _expectNonOverlapping(
          tester.getRect(kanbanOpen),
          tester.getRect(kanbanDiff),
          'board.pr.T-pr.open',
          'board.pr.T-pr.diff',
        );
        _expectNonOverlapping(
          tester.getRect(kanbanDiff),
          tester.getRect(kanbanCopy),
          'board.pr.T-pr.diff',
          'board.pr.T-pr.copy',
        );

        // Switch to List view and verify compact PR actions as well.
        await tester.tap(find.byKey(const Key('shell.board.view.list')));
        await tester.pumpAndSettle();

        final listOpen = find.byKey(const Key('shell.board.list.pr.T-pr.open'));
        final listDiff = find.byKey(const Key('shell.board.list.pr.T-pr.diff'));
        final listCopy = find.byKey(const Key('shell.board.list.pr.T-pr.copy'));
        _expectMinTarget(tester, listOpen, 'board.list.pr.T-pr.open');
        _expectMinTarget(tester, listDiff, 'board.list.pr.T-pr.diff');
        _expectMinTarget(tester, listCopy, 'board.list.pr.T-pr.copy');
        _expectNonOverlapping(
          tester.getRect(listOpen),
          tester.getRect(listDiff),
          'board.list.pr.T-pr.open',
          'board.list.pr.T-pr.diff',
        );
        _expectNonOverlapping(
          tester.getRect(listDiff),
          tester.getRect(listCopy),
          'board.list.pr.T-pr.diff',
          'board.list.pr.T-pr.copy',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'GitDiffTab rows, gutter add-comment button, mode toggles, inline review actions, and PR bar controls are >= 24x24 and non-overlapping',
      (tester) async {
        const projPath = '/tmp/demo-diff';
        const sampleDiff = '''diff --git a/lib/demo.dart b/lib/demo.dart
index 1111111..2222222 100644
--- a/lib/demo.dart
+++ b/lib/demo.dart
@@ -1,3 +1,4 @@
 void main() {
-  print('old');
+  print('new');
+  print('extra');
 }
''';
        const projView = ProjectView(
          name: 'demo',
          kind: 'local',
          path: projPath,
        );
        final fake = FakeTransport(initialProjects: const [projView]);
        fake.gitStatuses[projPath] = const GitStatusView(
          isGitRepo: true,
          repoRoot: projPath,
          branch: 'feat/target-size',
          files: [
            GitChangedFileView(
              path: 'lib/demo.dart',
              absolutePath: '$projPath/lib/demo.dart',
              status: 'M',
              added: 2,
              removed: 1,
              unstaged: true,
            ),
          ],
          totalAdded: 2,
          totalRemoved: 1,
        );
        fake.gitDiffs['lib/demo.dart'] = const GitFileDiffView(
          repoRoot: projPath,
          filePath: 'lib/demo.dart',
          absolutePath: '$projPath/lib/demo.dart',
          status: 'M',
          added: 2,
          removed: 1,
          diff: sampleDiff,
        );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        addTearDown(conn.close);
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        await tester.pumpWidget(
          BlocProvider<ConnectionBloc>.value(
            value: conn,
            child: _wrapTestApp(
              SizedBox(
                width: 960,
                height: 680,
                child: GitDiffTab(
                  tab: const RightPanelTab(
                    id: 'diff-a11y',
                    kind: RightPanelTabKind.diff,
                    rootPath: projPath,
                    projectName: 'demo',
                    ordinal: 1,
                  ),
                  projects: const [projView],
                  onQuoteFromFile: (
                    selectedText, {
                    required filePath,
                    projectName,
                  }) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Toolbar & file header controls.
        final toolbarOverflow = find.byKey(
          const Key('shell.gitDiff.toolbarOverflow'),
        );
        _expectMinTarget(tester, toolbarOverflow, 'gitDiff.toolbarOverflow');
        await tester.tap(toolbarOverflow);
        await tester.pumpAndSettle();
        final modeUnified = find.byKey(const Key('shell.gitDiff.mode.unified'));
        final modeSplit = find.byKey(const Key('shell.gitDiff.mode.split'));
        _expectMinTarget(tester, modeUnified, 'gitDiff.mode.unified');
        _expectMinTarget(tester, modeSplit, 'gitDiff.mode.split');
        _expectNonOverlapping(
          tester.getRect(modeUnified),
          tester.getRect(modeSplit),
          'gitDiff.mode.unified',
          'gitDiff.mode.split',
        );
        await tester.tap(toolbarOverflow);
        await tester.pumpAndSettle();
        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.gitDiff.repoSelector')),
          'gitDiff.repoSelector',
        );
        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.gitDiff.scopeButton')),
          'gitDiff.scopeButton',
        );
        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.gitDiff.stageFileButton')),
          'gitDiff.stageFileButton',
        );
        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.gitDiff.quoteToChatButton')),
          'gitDiff.quoteToChatButton',
        );

        // Unified diff rows must be >= 24px tall and non-overlapping.
        final line0 = find.byKey(const Key('shell.gitDiff.line.0'));
        final line1 = find.byKey(const Key('shell.gitDiff.line.1'));
        _expectMinTarget(tester, line0, 'gitDiff.line.0');
        _expectMinTarget(tester, line1, 'gitDiff.line.1');
        final line0Rect = tester.getRect(line0);
        final line1Rect = tester.getRect(line1);
        _expectNonOverlapping(
          line0Rect,
          line1Rect,
          'gitDiff.line.0',
          'gitDiff.line.1',
        );

        // Select line 0 to reveal _GutterAddCommentButton and verify 24x24px
        // hit area is contained within line 0 without overlapping line 1.
        await tester.tap(line0);
        await tester.pumpAndSettle();
        final addCommentBtn = find.byKey(
          const Key('shell.gitDiff.addComment.0'),
        );
        _expectMinTarget(tester, addCommentBtn, 'gitDiff.addComment.0');
        final addBtnRect = tester.getRect(addCommentBtn);
        expect(addBtnRect.top, greaterThanOrEqualTo(line0Rect.top));
        expect(addBtnRect.bottom, lessThanOrEqualTo(line0Rect.bottom));
        _expectNonOverlapping(
          addBtnRect,
          line1Rect,
          'gitDiff.addComment.0',
          'gitDiff.line.1',
        );

        // Switch to Split mode and verify split gutter button >= 24x24px.
        await tester.tap(toolbarOverflow);
        await tester.pumpAndSettle();
        await tester.tap(modeSplit);
        await tester.pumpAndSettle();
        final splitAddBtn = find.byKey(
          const Key('shell.gitDiff.splitAddComment.L.0'),
        );
        _expectMinTarget(tester, splitAddBtn, 'gitDiff.splitAddComment.L.0');

        // InlineReviewCommentCard (narrow 320px width) + StickyReviewBar + GitPrActionBar.
        const draft = ReviewCommentDraft(
          id: 'c-1',
          filePath: 'lib/demo.dart',
          startLine: 2,
          endLine: 2,
          side: 'new',
          codeSnippet: "+  print('new');",
          body: 'Use structured logger instead of print.',
        );
        await tester.pumpWidget(
          _wrapTestApp(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 320,
                  child: InlineReviewCommentCard(
                    draft: draft,
                    onSaveEdit: (_) {},
                    onDelete: () {},
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: 480,
                  child: StickyReviewBar(
                    commentCount: 1,
                    fileCount: 1,
                    onSubmit: () {},
                    onClear: () {},
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: 640,
                  child: GitPrActionBar(
                    status: const GitStatusView(
                      isGitRepo: true,
                      repoRoot: projPath,
                      branch: 'feat/target-size',
                      files: [
                        GitChangedFileView(
                          path: 'lib/demo.dart',
                          absolutePath: '$projPath/lib/demo.dart',
                          status: 'M',
                          added: 2,
                          removed: 1,
                          unstaged: true,
                        ),
                      ],
                      totalAdded: 2,
                      totalRemoved: 1,
                    ),
                    prStatus: const PrStatusView(
                      isGitRepo: true,
                      repoRoot: projPath,
                      ghAvailable: true,
                      ghAuthenticated: true,
                      branch: 'feat/target-size',
                      pr: PullRequestInfoView(
                        number: 42,
                        title: 'Enforce 24px min target size',
                        state: 'OPEN',
                        url: 'https://github.com/50ways2sayhard/superagent/pull/42',
                      ),
                    ),
                    prLoading: false,
                    mutationBusy: false,
                    mutationError: null,
                    mutationNotice: null,
                    onCommitOrPush: () {},
                    onCreatePr: () {},
                    onOpenPr: () {},
                    onFixChecks: () {},
                    onMergePr: () {},
                    onDismissFeedback: () {},
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        final editBtn = find.byKey(const Key('shell.gitDiff.commentEdit.c-1'));
        final deleteBtn = find.byKey(
          const Key('shell.gitDiff.commentDelete.c-1'),
        );
        _expectMinTarget(tester, editBtn, 'gitDiff.commentEdit.c-1');
        _expectMinTarget(tester, deleteBtn, 'gitDiff.commentDelete.c-1');
        _expectNonOverlapping(
          tester.getRect(editBtn),
          tester.getRect(deleteBtn),
          'gitDiff.commentEdit.c-1',
          'gitDiff.commentDelete.c-1',
        );

        final clearBtn = find.byKey(
          const Key('shell.gitDiff.clearReviewButton'),
        );
        final submitBtn = find.byKey(
          const Key('shell.gitDiff.submitReviewButton'),
        );
        _expectMinTarget(tester, clearBtn, 'gitDiff.clearReviewButton');
        _expectMinTarget(tester, submitBtn, 'gitDiff.submitReviewButton');
        _expectNonOverlapping(
          tester.getRect(clearBtn),
          tester.getRect(submitBtn),
          'gitDiff.clearReviewButton',
          'gitDiff.submitReviewButton',
        );

        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.gitDiff.prBadge')),
          'gitDiff.prBadge',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'TicketSessionStepRow stepToggle uses FocusableInteractiveControl (>= 24px) and ControlActionReceiptStrip open link is >= 24x24',
      (tester) async {
        const step = TicketActivity(
          id: 99,
          assignmentId: 'A-1',
          kind: 'tool',
          text: 'Running tests',
          at: 1700000000000,
          meta: ActivityMeta(
            tool: 'bash',
            status: 'ok',
            durationMs: 420,
            target: 'flutter test',
            inputSummary: 'flutter test --no-pub',
          ),
        );
        const receipt = ControlActionReceipt(
          domain: 'settings',
          action: 'update',
          summary: 'Updated workspace configuration',
          navSection: 'general',
        );

        await tester.pumpWidget(
          _wrapTestApp(
            SizedBox(
              width: 480,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: const [
                  TicketSessionStepRow(activity: step),
                  SizedBox(height: 12),
                  ControlActionReceiptStrip(
                    messageId: 7,
                    index: 0,
                    receipt: receipt,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final stepToggle = find.byKey(
          const Key('shell.execution.stepToggle.99'),
        );
        _expectMinTarget(tester, stepToggle, 'shell.execution.stepToggle.99');
        expect(tester.widget(stepToggle), isA<FocusableInteractiveControl>());
        expect(
          find.descendant(of: stepToggle, matching: find.byType(InkWell)),
          findsNothing,
        );

        final receiptOpen = find.byKey(
          const Key('shell.controlReceipt.open.7.0'),
        );
        _expectMinTarget(tester, receiptOpen, 'shell.controlReceipt.open.7.0');
      },
    );

    testWidgets(
      'showConfirmActionDialog insets body content from FDialog outer edges',
      (tester) async {
        await tester.pumpWidget(
          _wrapTestApp(
            Builder(
              builder: (context) => SaButton.custom(
                key: const Key('test.openConfirm'),
                onPressed: () => showConfirmActionDialog(
                  context,
                  title: '删除项目？',
                  description: '删除后将移除配置。',
                  confirmLabel: '确认删除',
                  destructive: true,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('test.openConfirm')));
        await tester.pumpAndSettle();

        final dialogRect = tester.getRect(find.byType(SaDialog));
        final titleRect = tester.getRect(find.text('删除项目？'));
        final confirmRect = tester.getRect(
          find.byKey(const Key('shell.confirmDialog.confirm')),
        );
        expect(titleRect.top - dialogRect.top, greaterThanOrEqualTo(20.0));
        expect(titleRect.left - dialogRect.left, greaterThanOrEqualTo(20.0));
        expect(
          dialogRect.right - confirmRect.right,
          greaterThanOrEqualTo(20.0),
        );
        expect(
          dialogRect.bottom - confirmRect.bottom,
          greaterThanOrEqualTo(20.0),
        );

        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
      },
    );
  });

  group('Desktop SaCheckbox minimum 24px target size', () {
    for (final entry in <(String, AppThemeData, SaTokens, ThemeData)>[
      (
        'light',
        systemCjkLightDesktopTheme,
        SaTokens.light,
        ThemeData.light().copyWith(extensions: const [AppVisualTokens.light]),
      ),
      (
        'dark',
        systemCjkDarkDesktopTheme,
        SaTokens.dark,
        ThemeData.dark().copyWith(extensions: const [AppVisualTokens.dark]),
      ),
    ]) {
      final (themeName, appTheme, saTokens, materialTheme) = entry;

      testWidgets(
        'single-line body.xs and default sm SaCheckbox meet 24px height, keep 16px box, and toggle on top-edge tap ($themeName)',
        (tester) async {
          var xsValue = false;
          var smValue = false;

          await tester.pumpWidget(
            MaterialApp(
              theme: materialTheme,
              home: SaTheme(
                data: saTokens,
                child: AppTheme(
                  data: appTheme,
                  child: Scaffold(
                    body: Center(
                      child: StatefulBuilder(
                        builder: (context, setState) => Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SaCheckbox(
                              key: const Key('checkbox.bodyXs'),
                              value: xsValue,
                              labelWidget: Text(
                                '暂存全部安全变更',
                                style: appTheme.typography.body.xs,
                              ),
                              onChanged: (v) =>
                                  setState(() => xsValue = v ?? false),
                            ),
                            SaCheckbox(
                              key: const Key('checkbox.defaultSm'),
                              value: smValue,
                              label: '执行插件目录内准备步骤',
                              onChanged: (v) =>
                                  setState(() => smValue = v ?? false),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          final xsFinder = find.byKey(const Key('checkbox.bodyXs'));
          final smFinder = find.byKey(const Key('checkbox.defaultSm'));
          _expectMinTarget(tester, xsFinder, 'body.xs SaCheckbox ($themeName)');
          _expectMinTarget(
            tester,
            smFinder,
            'default sm SaCheckbox ($themeName)',
          );

          // Visual checkbox square remains 16x16.
          final xsVisualBox = tester.getSize(
            find.descendant(
              of: xsFinder,
              matching: find.byType(AnimatedContainer),
            ),
          );
          expect(xsVisualBox, const Size(16.0, 16.0));

          // Tapping 2.0px below the top edge toggles the checkbox.
          final xsRect = tester.getRect(xsFinder);
          await tester.tapAt(Offset(xsRect.left + 8, xsRect.top + 2));
          await tester.pump();
          expect(xsValue, isTrue);

          final smRect = tester.getRect(smFinder);
          await tester.tapAt(Offset(smRect.left + 8, smRect.top + 2));
          await tester.pump();
          expect(smValue, isTrue);
        },
      );

      testWidgets(
        'stacked body.xs SaCheckbox rows in a Column have >= 24px height and zero overlap ($themeName)',
        (tester) async {
          final selected = <int>{};

          await tester.pumpWidget(
            MaterialApp(
              theme: materialTheme,
              home: SaTheme(
                data: saTokens,
                child: AppTheme(
                  data: appTheme,
                  child: Scaffold(
                    body: Center(
                      child: StatefulBuilder(
                        builder: (context, setState) => Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (var i = 0; i < 3; i++)
                              SaCheckbox(
                                key: Key('checkbox.stacked.$i'),
                                value: selected.contains(i),
                                labelWidget: Text(
                                  'MCP Server $i (mcp-$i · 只读)',
                                  style: appTheme.typography.body.xs,
                                ),
                                onChanged: (v) => setState(() {
                                  if (v ?? false) {
                                    selected.add(i);
                                  } else {
                                    selected.remove(i);
                                  }
                                }),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          final rects = <Rect>[];
          for (var i = 0; i < 3; i++) {
            final finder = find.byKey(Key('checkbox.stacked.$i'));
            _expectMinTarget(
              tester,
              finder,
              'stacked SaCheckbox #$i ($themeName)',
            );
            rects.add(tester.getRect(finder));
          }

          for (var i = 0; i < rects.length; i++) {
            for (var j = i + 1; j < rects.length; j++) {
              _expectNonOverlapping(
                rects[i],
                rects[j],
                'stacked SaCheckbox #$i ($themeName)',
                'stacked SaCheckbox #$j ($themeName)',
              );
            }
          }

          // Top-edge tap on the middle row toggles only row 1.
          await tester.tapAt(Offset(rects[1].left + 8, rects[1].top + 2));
          await tester.pump();
          expect(selected, equals({1}));
        },
      );
    }
  });
}
