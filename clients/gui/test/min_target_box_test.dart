import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/pasteboard_images.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/editorial_card_primitives.dart';
import 'package:superagent_gui/core/widgets/layout_primitives.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_metadata_strip.dart';
import 'package:superagent_gui/features/plans/ui/plan_steps_graph.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/composer_mentions.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';

import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

const String _kTinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

Widget _wrapTestApp(Widget child) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const [AppVisualTokens.light],
    ),
    home: FTheme(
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
                  icon: FLucideIcons.quote,
                  label: '引用',
                  onTap: () {},
                ),
                const SizedBox(width: 4),
                EditorialGhostAction(
                  key: const Key('ghost.compact'),
                  icon: FLucideIcons.quote,
                  label: '引用',
                  compact: true,
                  onTap: () {},
                ),
                const SizedBox(width: 4),
                EditorialGhostAction(
                  key: const Key('ghost.iconOnly'),
                  icon: FLucideIcons.x,
                  label: '',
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
        matching: find.byIcon(FLucideIcons.x),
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

        // 1. Left sidebar controls: expandToggle + _SwitcherClearButton.
        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.nav.plans.expandToggle')),
          'shell.nav.plans.expandToggle',
        );
        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.header.projectScope.clear')),
          'shell.header.projectScope.clear',
        );

        // 2. Composer controls: clearScopePill + composerImageRemove.
        _expectMinTarget(
          tester,
          find.byKey(const Key('shell.composer.clearScopePill')),
          'shell.composer.clearScopePill',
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
}
