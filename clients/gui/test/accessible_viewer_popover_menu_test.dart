import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/accessible_hover_focus_popover.dart';
import 'package:superagent_gui/core/widgets/accessible_interactive_viewer.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
import 'package:superagent_gui/core/widgets/mermaid_code_block.dart';
import 'package:superagent_gui/core/widgets/message_image_thumbnails.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_minimap.dart';
import 'package:superagent_gui/features/plans/ui/plan_steps_graph.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';

import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

// Valid 1x1 transparent PNG in base64.
const String _kTinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

Widget _wrapTestApp(Widget child) {
  final theme = ThemeData(
    brightness: Brightness.light,
    extensions: const [AppVisualTokens.light],
  );
  return MaterialApp(
    theme: theme,
    home: FTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(body: child),
    ),
  );
}

Matrix4 _viewerMatrix(WidgetTester tester, Finder viewerScope) {
  final iv = tester.widget<InteractiveViewer>(
    find.descendant(of: viewerScope, matching: find.byType(InteractiveViewer)),
  );
  return iv.transformationController!.value;
}

void main() {
  group('AccessibleInteractiveViewer primitive', () {
    testWidgets(
      'supports keyboard zoom (+/-/0), arrow & Shift+arrow panning, single-pointer buttons, and close button',
      (tester) async {
        final controller = TransformationController();
        addTearDown(controller.dispose);
        var closed = false;

        await tester.pumpWidget(
          _wrapTestApp(
            SizedBox(
              width: 600,
              height: 400,
              child: AccessibleInteractiveViewer(
                key: const Key('test.viewer'),
                controller: controller,
                autofocus: true,
                minScale: 0.5,
                maxScale: 4.0,
                zoomStep: 0.25,
                panStep: 40,
                largePanStep: 120,
                onClose: () => closed = true,
                closeSemanticLabel: '关闭测试视图',
                closeKey: const Key('test.viewer.close'),
                zoomOutKey: const Key('test.viewer.zoomOut'),
                zoomResetKey: const Key('test.viewer.zoomReset'),
                zoomInKey: const Key('test.viewer.zoomIn'),
                panUpKey: const Key('test.viewer.panUp'),
                panDownKey: const Key('test.viewer.panDown'),
                panLeftKey: const Key('test.viewer.panLeft'),
                panRightKey: const Key('test.viewer.panRight'),
                child: const SizedBox(
                  width: 300,
                  height: 200,
                  child: Center(child: Text('Canvas')),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Keyboard '+' zooms in to 125%.
        await tester.sendKeyEvent(LogicalKeyboardKey.equal);
        await tester.pumpAndSettle();
        expect(controller.value.getMaxScaleOnAxis(), closeTo(1.25, 0.01));
        expect(find.text('125%'), findsOneWidget);

        // Keyboard '-' zooms back out to 100%.
        await tester.sendKeyEvent(LogicalKeyboardKey.minus);
        await tester.pumpAndSettle();
        expect(controller.value.getMaxScaleOnAxis(), closeTo(1.0, 0.01));
        expect(find.text('100%'), findsOneWidget);

        // ArrowRight pans by -40px on X; Shift+ArrowDown pans by -120px on Y.
        final txBefore = controller.value.storage[12];
        final tyBefore = controller.value.storage[13];
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(controller.value.storage[12], closeTo(txBefore - 40, 0.1));

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(controller.value.storage[13], closeTo(tyBefore - 120, 0.1));

        // Keyboard '0' resets transform to identity.
        await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
        await tester.pumpAndSettle();
        expect(controller.value, Matrix4.identity());

        // Single-pointer buttons pan and zoom without dragging.
        await tester.tap(find.byKey(const Key('test.viewer.zoomIn')));
        await tester.pumpAndSettle();
        expect(controller.value.getMaxScaleOnAxis(), closeTo(1.25, 0.01));

        final txAfterZoom = controller.value.storage[12];
        await tester.tap(find.byKey(const Key('test.viewer.panLeft')));
        await tester.pumpAndSettle();
        expect(controller.value.storage[12], closeTo(txAfterZoom + 40, 0.1));

        await tester.tap(find.byKey(const Key('test.viewer.zoomReset')));
        await tester.pumpAndSettle();
        expect(controller.value, Matrix4.identity());

        // Close button is focusable and invokes onClose.
        await tester.tap(find.byKey(const Key('test.viewer.close')));
        await tester.pumpAndSettle();
        expect(closed, isTrue);
      },
    );

    testWidgets(
      'does not hijack + / - / 0 / arrow typing inside a focused FTextField',
      (tester) async {
        final viewerController = TransformationController();
        final textController = TextEditingController();
        addTearDown(() {
          viewerController.dispose();
          textController.dispose();
        });

        await tester.pumpWidget(
          _wrapTestApp(
            Column(
              children: [
                FTextField(
                  key: const Key('test.isolatedInput'),
                  control: FTextFieldControl.managed(
                    controller: textController,
                  ),
                  label: const Text('输入'),
                ),
                Expanded(
                  child: AccessibleInteractiveViewer(
                    controller: viewerController,
                    child: const Center(child: Text('Image')),
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(EditableText));
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.equal);
        await tester.sendKeyEvent(LogicalKeyboardKey.minus);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();

        expect(viewerController.value, Matrix4.identity());
      },
    );
  });

  group('FocusableInteractiveControl read-only focusable support', () {
    testWidgets(
      'allows Tab focus, focus/hover callbacks, and non-button focusable semantics when focusableWhenReadOnly is true and onTap is null',
      (tester) async {
        final handle = tester.ensureSemantics();
        var focused = false;
        var hovered = false;
        try {
          await tester.pumpWidget(
            _wrapTestApp(
              Center(
                child: FocusableInteractiveControl(
                  key: const Key('readonly.control'),
                  enabled: true,
                  focusableWhenReadOnly: true,
                  button: false,
                  onTap: null,
                  semanticLabel: '只读检查节点',
                  onFocusChanged: (v) => focused = v,
                  onHoverChanged: (v) => hovered = v,
                  child: const SizedBox(
                    width: 120,
                    height: 40,
                    child: Center(child: Text('ReadOnly')),
                  ),
                ),
              ),
            ),
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(focused, isTrue);

          final semantics = tester.getSemantics(
            find.byKey(const Key('readonly.control')),
          );
          expect(semantics.flagsCollection.isFocused, Tristate.isTrue);
          expect(semantics.flagsCollection.isButton, isFalse);

          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          addTearDown(mouse.removePointer);
          await mouse.addPointer(location: Offset.zero);
          await tester.pump();
          await mouse.moveTo(
            tester.getCenter(find.byKey(const Key('readonly.control'))),
          );
          await tester.pump();
          expect(hovered, isTrue);
        } finally {
          handle.dispose();
        }
      },
    );
  });

  group('AccessibleHoverFocusPopover Escape isolation', () {
    testWidgets(
      'Escape dismisses open popover without closing outer FDialog or moving focus, then second Escape closes dialog',
      (tester) async {
        await tester.pumpWidget(
          _wrapTestApp(
            Builder(
              builder: (context) => SaButton.custom(
                key: const Key('open.dialog'),
                onPressed: () {
                  showSaDialog<void>(
                    context: context,
                    builder: (ctx) => SaDialog.custom(
                      child: Builder(
                        builder: (ctx) {
                          var hovered = false;
                          var focused = false;
                          return StatefulBuilder(
                            builder: (context, setState) =>
                                AccessibleHoverFocusPopover(
                                  triggerHovered: hovered,
                                  triggerFocused: focused,
                                  overlayBuilder: (_) => Container(
                                    key: const Key('dialog.popoverCard'),
                                    padding: const EdgeInsets.all(12),
                                    child: const Text('Popover Detail'),
                                  ),
                                  child: FocusableInteractiveControl(
                                    key: const Key('dialog.popoverTrigger'),
                                    enabled: true,
                                    focusableWhenReadOnly: true,
                                    button: false,
                                    onTap: null,
                                    onHoverChanged: (v) =>
                                        setState(() => hovered = v),
                                    onFocusChanged: (v) =>
                                        setState(() => focused = v),
                                    child: const Padding(
                                      padding: EdgeInsets.all(12),
                                      child: Text('Trigger'),
                                    ),
                                  ),
                                ),
                          );
                        },
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open.dialog')));
        await tester.pumpAndSettle();

        // Focus trigger via keyboard Tab -> popover opens.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        final triggerFocus = FocusManager.instance.primaryFocus;
        expect(triggerFocus, isNotNull);
        expect(find.byKey(const Key('dialog.popoverCard')), findsOneWidget);

        // First Escape dismisses popover ONLY, keeping dialog open and focus on trigger.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('dialog.popoverCard')), findsNothing);
        expect(find.byKey(const Key('dialog.popoverTrigger')), findsOneWidget);
        expect(FocusManager.instance.primaryFocus, triggerFocus);

        // Second Escape now passes through to FDialog and closes it.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('dialog.popoverTrigger')), findsNothing);
      },
    );
  });

  group('MessageImageThumbnails lightbox accessibility', () {
    testWidgets(
      'lightbox provides AccessibleInteractiveViewer pan/zoom and focusable close button',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          final img = ImageAttachmentView.fromBytes(
            base64Decode(_kTinyPngBase64),
            'image/png',
          );
          await tester.pumpWidget(
            _wrapTestApp(Center(child: MessageImageThumbnails(images: [img]))),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byType(FocusableInteractiveControl));
          await tester.pumpAndSettle();

          final viewerFinder = find.byKey(
            const Key('shell.messageImage.lightbox.viewer'),
          );
          expect(viewerFinder, findsOneWidget);

          final closeFinder = find.byKey(
            const Key('shell.messageImage.lightbox.close'),
          );
          expect(closeFinder, findsOneWidget);
          final closeSemantics = tester.getSemantics(closeFinder);
          expect(closeSemantics.label, contains('关闭图片预览'));

          // Keyboard zoom in + pan right.
          await tester.sendKeyEvent(LogicalKeyboardKey.equal);
          await tester.pumpAndSettle();
          expect(
            _viewerMatrix(tester, viewerFinder).getMaxScaleOnAxis(),
            closeTo(1.25, 0.01),
          );

          await tester.tap(
            find.byKey(const Key('shell.messageImage.lightbox.panRight')),
          );
          await tester.pumpAndSettle();
          expect(
            _viewerMatrix(tester, viewerFinder).storage[12],
            isNot(closeTo(0.0, 0.01)),
          );

          // Focus and activate close button via keyboard Enter.
          final closeFocus = Focus.of(
            tester.element(
              find
                  .descendant(
                    of: closeFinder,
                    matching: find.byType(GestureDetector),
                  )
                  .first,
            ),
          );
          closeFocus.requestFocus();
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();

          expect(viewerFinder, findsNothing);
        } finally {
          handle.dispose();
        }
      },
    );
  });

  group('ConversationMinimap keyboard focus, hoverable card, and Escape', () {
    testWidgets(
      'focusing dot opens preview card, hovering card keeps it open, Escape dismisses while keeping focus',
      (tester) async {
        final turns = [
          MinimapTurn(
            id: 't1',
            targetId: 'm1',
            entryIndex: 0,
            totalEntries: 2,
            turnNumber: 1,
            totalTurns: 2,
            promptPreview: 'First prompt preview',
            replyPreview: 'First reply preview',
            onTap: () {},
          ),
          MinimapTurn(
            id: 't2',
            targetId: 'm2',
            entryIndex: 1,
            totalEntries: 2,
            turnNumber: 2,
            totalTurns: 2,
            promptPreview: 'Second prompt preview',
            replyPreview: 'Second reply preview',
            onTap: () {},
          ),
        ];

        await tester.pumpWidget(
          _wrapTestApp(
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(right: 16),
                child: ConversationMinimap(turns: turns),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tab focuses first minimap dot and opens preview card.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();

        final previewFinder = find.byKey(
          const Key('shell.conversation.minimap.preview'),
        );
        expect(previewFinder, findsOneWidget);
        expect(find.text('First prompt preview'), findsOneWidget);

        // Move pointer onto the preview card and blur/unhover trigger -> card stays open.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await tester.pump();
        await mouse.moveTo(tester.getCenter(previewFinder));
        await tester.pump(const Duration(milliseconds: 250));
        expect(previewFinder, findsOneWidget);

        // Pressing Escape hides the preview card while keeping focus on the dot.
        final focusedNodeBefore = FocusManager.instance.primaryFocus;
        expect(focusedNodeBefore, isNotNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(previewFinder, findsNothing);
        expect(FocusManager.instance.primaryFocus, focusedNodeBefore);
      },
    );
  });

  group('PlanStepsGraphView read-only focus, popover, and pan/zoom', () {
    final steps = [
      const PlanStepView(
        id: 1,
        stepKey: 'S1',
        title: 'Design schema',
        description: 'Define normalized tables and indexes',
        order: 0,
        dependsOn: [],
        role: 'architect',
      ),
      const PlanStepView(
        id: 2,
        stepKey: 'S2',
        title: 'Implement API',
        description: 'Expose CRUD endpoints',
        order: 1,
        dependsOn: ['S1'],
        role: 'coder',
      ),
    ];

    testWidgets(
      'read-only graph (selectable: false) allows Tab focus on nodes, opens detail popover, keeps it hoverable, and dismisses on Escape',
      (tester) async {
        await tester.pumpWidget(
          _wrapTestApp(
            SizedBox(
              width: 800,
              height: 420,
              child: PlanStepsGraphView(steps: steps),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('悬浮或聚焦节点查看详情'), findsOneWidget);

        // Tab focuses S1 step node even though onSelectStep is null.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();

        final overlayFinder = find.byKey(
          const Key('plans.detail.stepTooltipOverlay.S1'),
        );
        expect(overlayFinder, findsOneWidget);
        expect(
          find.textContaining('Define normalized tables and indexes'),
          findsOneWidget,
        );

        // Moving pointer onto the detail card keeps it open.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await tester.pump();
        await mouse.moveTo(tester.getCenter(overlayFinder));
        await tester.pump(const Duration(milliseconds: 250));
        expect(overlayFinder, findsOneWidget);

        // Pressing Escape dismisses detail popover while keeping focus on S1.
        final focusedBefore = FocusManager.instance.primaryFocus;
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(overlayFinder, findsNothing);
        expect(FocusManager.instance.primaryFocus, focusedBefore);
      },
    );

    testWidgets(
      'fullscreen graph supports single-pointer pan & zoom buttons and keyboard shortcuts',
      (tester) async {
        await tester.pumpWidget(
          _wrapTestApp(
            SizedBox(
              width: 800,
              height: 500,
              child: PlanStepsGraphView(steps: steps, fillAvailableSpace: true),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final viewerFinder = find.byKey(
          const Key('plans.detail.stepsGraph.viewer'),
        );
        expect(viewerFinder, findsOneWidget);

        await tester.tap(
          find.byKey(const Key('plans.detail.stepsGraph.panDown')),
        );
        await tester.pumpAndSettle();
        expect(_viewerMatrix(tester, viewerFinder).storage[13], lessThan(0.0));

        await tester.tap(
          find.byKey(const Key('plans.detail.stepsGraph.zoomReset')),
        );
        await tester.pumpAndSettle();
        expect(_viewerMatrix(tester, viewerFinder), Matrix4.identity());
      },
    );
  });

  group('MermaidCodeBlock fullscreen viewer pan & zoom', () {
    testWidgets(
      'supports single-pointer pan & zoom buttons with preserved keys',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1000, 700));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _wrapTestApp(
            const SizedBox(
              width: 600,
              height: 360,
              child: MermaidCodeBlock(
                source: 'graph TD\nA[Start] --> B[End]',
                closed: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('markdown.mermaid.expand')));
        await tester.pumpAndSettle();

        final viewerFinder = find.byKey(
          const Key('markdown.mermaid.fullscreen.viewer'),
        );
        expect(viewerFinder, findsOneWidget);
        expect(
          find.byKey(const Key('markdown.mermaid.fullscreen.zoomOut')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('markdown.mermaid.fullscreen.zoomIn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('markdown.mermaid.fullscreen.zoomReset')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('markdown.mermaid.fullscreen.zoomFit')),
          findsOneWidget,
        );

        final txBefore = _viewerMatrix(tester, viewerFinder).storage[12];
        await tester.tap(
          find.byKey(const Key('markdown.mermaid.fullscreen.panLeft')),
        );
        await tester.pumpAndSettle();
        expect(
          _viewerMatrix(tester, viewerFinder).storage[12],
          greaterThan(txBefore),
        );
      },
    );
  });

  Future<(ConnectionBloc, ShellLayoutCubit, RightDockCubit)> pumpShell(
    WidgetTester tester, {
    FakeTransport? fake,
  }) async {
    final transport = fake ?? FakeTransport();
    final bloc = ConnectionBloc(
      clientFactory: ({required baseUrl, required token}) => transport,
    );
    final layout = ShellLayoutCubit();
    late RightDockCubit dock;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      bloc.close();
      layout.close();
      dock.close();
    });
    final terminalRegistry = TerminalSessionRegistry(
      connection: bloc,
      adapterFactory: FakeTerminalEmulatorAdapter.new,
    );
    addTearDown(terminalRegistry.dispose);
    dock = RightDockCubit(
      connection: bloc,
      onTabClosed: (tab) => terminalRegistry.disposeTabById(tab.id),
      onReset: (tabs) =>
          terminalRegistry.disposeAllByIds(tabs.map((t) => t.id)),
    );
    await tester.pumpWidget(
      SuperAgentGuiApp(
        connectionBloc: bloc,
        layoutCubit: layout,
        rightDockCubit: dock,
        terminalSessionRegistry: terminalRegistry,
      ),
    );
    await tester.pumpAndSettle();
    bloc.add(
      const ConnectionRequested(
        hubUrl: 'http://127.0.0.1:7788',
        token: 'alice-token',
      ),
    );
    await tester.pumpAndSettle();
    layout.openInspector();
    await tester.pumpAndSettle();
    return (bloc, layout, dock);
  }

  group('RightDockPane terminal tab rename via F2 and rename button', () {
    testWidgets(
      'focusing a terminal tab and pressing F2 or activating rename button opens rename dialog and updates custom title',
      (tester) async {
        final (_, _, dock) = await pumpShell(tester);

        // Open a terminal tab via the dock add menu.
        await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.add.terminal')));
        await tester.pumpAndSettle();

        final termTab = dock.state.tabs.firstWhere(
          (t) => t.kind == RightPanelTabKind.terminal,
        );
        final tabChipFinder = find.byKey(
          Key('shell.rightDock.tab.${termTab.id}'),
        );
        expect(tabChipFinder, findsOneWidget);

        // 1. Focus terminal tab and press F2 -> rename dialog opens.
        final tabFocus = Focus.of(
          tester.element(
            find
                .descendant(of: tabChipFinder, matching: find.byType(Row))
                .first,
          ),
        );
        tabFocus.requestFocus();
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.f2);
        await tester.pumpAndSettle();
        expect(find.text('重命名终端标签'), findsOneWidget);

        await tester.enterText(find.byType(EditableText).last, '构建终端');
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();

        expect(
          dock.state.tabs.firstWhere((t) => t.id == termTab.id).customTitle,
          '构建终端',
        );

        // 2. Activate focusable rename trigger button -> dialog opens again.
        final renameBtnFinder = find.byKey(
          Key('shell.rightDock.rename.${termTab.id}'),
        );
        expect(renameBtnFinder, findsOneWidget);
        await tester.tap(renameBtnFinder);
        await tester.pumpAndSettle();
        expect(find.text('重命名终端标签'), findsOneWidget);

        await tester.enterText(find.byType(EditableText).last, '调试终端');
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();

        expect(
          dock.state.tabs.firstWhere((t) => t.id == termTab.id).customTitle,
          '调试终端',
        );
        await tester.pump(const Duration(milliseconds: 600));
      },
    );
  });

  group('FileBrowserTab row actions menu and image preview pan/zoom', () {
    testWidgets(
      'Shift+F10 and row actions button expose 引用到会话/复制路径/复制文件名 and image preview supports AccessibleInteractiveViewer',
      (tester) async {
        String? copiedClipboard;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>;
                copiedClipboard = args['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        const projPath = '/Users/alice/Documents/projects/superagent';
        final fake = _FilesAndImageFakeTransport(projPath: projPath);
        await pumpShell(tester, fake: fake);

        await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.add.files')));
        await tester.pumpAndSettle();

        final fileRowFinder = find.byKey(
          const Key('shell.fileBrowser.file.README.md'),
        );
        expect(fileRowFinder, findsOneWidget);

        // 1. Focus file row and press Shift+F10 -> opens menu with all 3 actions.
        final rowFocus = Focus.of(
          tester.element(
            find.descendant(
              of: fileRowFinder,
              matching: find.text('README.md'),
            ),
          ),
        );
        rowFocus.requestFocus();
        await tester.pumpAndSettle();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.f10);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();

        expect(find.text('引用到会话'), findsOneWidget);
        expect(find.text('复制路径'), findsOneWidget);
        expect(find.text('复制文件名'), findsOneWidget);

        // Activate 复制文件名 -> copies filename to clipboard.
        await tester.tap(
          find.byKey(
            const Key('shell.fileBrowser.contextMenu.copyName.README.md'),
          ),
        );
        await tester.pumpAndSettle();
        expect(copiedClipboard, 'README.md');

        // 2. Activate row actions button -> opens menu and triggers 复制路径.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.fileActions.README.md')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const Key('shell.fileBrowser.contextMenu.copyPath.README.md'),
          ),
        );
        await tester.pumpAndSettle();
        expect(copiedClipboard, '$projPath/README.md');

        // 3. Open image preview -> supports single-pointer zoom & pan controls.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.file.diagram.png')),
        );
        await tester.pumpAndSettle();

        final previewFinder = find.byKey(
          const Key('shell.fileBrowser.imagePreview'),
        );
        expect(previewFinder, findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.imagePreview.zoomIn')),
        );
        await tester.pumpAndSettle();
        expect(
          _viewerMatrix(tester, previewFinder).getMaxScaleOnAxis(),
          closeTo(1.25, 0.01),
        );

        final txBefore = _viewerMatrix(tester, previewFinder).storage[12];
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.imagePreview.panRight')),
        );
        await tester.pumpAndSettle();
        expect(
          _viewerMatrix(tester, previewFinder).storage[12],
          lessThan(txBefore),
        );
      },
    );
  });
}

class _FilesAndImageFakeTransport extends FakeTransport {
  final String projPath;

  _FilesAndImageFakeTransport({required this.projPath})
    : super(
        initialProjects: [
          ProjectView(name: 'superagent', kind: 'local', path: projPath),
        ],
      ) {
    final pngBytes = base64Decode(_kTinyPngBase64);
    filePreviews['$projPath/README.md'] = FsFilePreviewView(
      path: '$projPath/README.md',
      name: 'README.md',
      kind: 'text',
      encoding: 'utf-8',
      mime: 'text/markdown',
      content: '# Hello',
      sizeBytes: 7,
    );
    filePreviews['$projPath/diagram.png'] = FsFilePreviewView(
      path: '$projPath/diagram.png',
      name: 'diagram.png',
      kind: 'image',
      encoding: 'base64',
      mime: 'image/png',
      content: _kTinyPngBase64,
      sizeBytes: pngBytes.length,
    );
  }

  @override
  Future<FsListingView> listFsEntries({
    String? path,
    bool showHidden = false,
  }) async {
    return FsListingView(
      path: projPath,
      home: '/Users/alice',
      parent: '/Users/alice/Documents/projects',
      isGit: true,
      entries: [
        FsEntryView(
          name: 'README.md',
          path: '$projPath/README.md',
          kind: 'file',
          sizeBytes: 7,
        ),
        FsEntryView(
          name: 'diagram.png',
          path: '$projPath/diagram.png',
          kind: 'file',
          sizeBytes: 68,
        ),
      ],
    );
  }
}
