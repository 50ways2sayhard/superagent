import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/widgets/markdown_message_body.dart';
import 'package:superagent_gui/core/widgets/mermaid_code_block.dart';
import 'package:superagent_gui/core/widgets/message_image_thumbnails.dart';
import 'package:superagent_gui/core/widgets/person_source_avatar.dart';
import 'package:superagent_gui/core/widgets/role_avatar.dart';
import 'package:superagent_gui/core/widgets/semantic_heading.dart';
import 'package:superagent_gui/core/widgets/stage_scaffold.dart';
import 'package:superagent_gui/core/widgets/web_context_menu_scope.dart';
import 'package:superagent_gui/main.dart' as app_main;
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/connect/ui/connect_view.dart';
import 'package:superagent_gui/features/conversation/ui/cards/question_context_block.dart';
import 'package:superagent_gui/features/file_browser/ui/file_type_icon.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_form_sections.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';

import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

// 1x1 transparent PNG.
final Uint8List _kSamplePngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);
final String _kSamplePngBase64 = base64Encode(_kSamplePngBytes);
final String _kSamplePngDataUri = 'data:image/png;base64,$_kSamplePngBase64';

Widget _wrapWithTheme(Widget child) {
  return MaterialApp(
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  setUp(clearMermaidSceneCache);

  group('SemanticHeading', () {
    testWidgets('sets isHeader flag and clamps headingLevel to 1..6', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _wrapWithTheme(
            const Column(
              children: [
                SemanticHeading(level: 2, child: Text('Section Title')),
                SemanticHeading(level: 9, child: Text('Clamped Title')),
              ],
            ),
          ),
        );
        final sectionNode = tester.getSemantics(find.text('Section Title'));
        expect(sectionNode.flagsCollection.isHeader, isTrue);
        expect(sectionNode.headingLevel, 2);

        final clampedNode = tester.getSemantics(find.text('Clamped Title'));
        expect(clampedNode.flagsCollection.isHeader, isTrue);
        expect(clampedNode.headingLevel, 6);
      } finally {
        handle.dispose();
      }
    });

    testWidgets('MarkdownMessageBody headings expose header semantics', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _wrapWithTheme(
            const SizedBox(
              width: 600,
              child: MarkdownMessageBody(data: '# 主标题\n\n## 次级标题\n\n正文段落。'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final h1Semantics = tester.getSemantics(
          find.byWidgetPredicate((w) => w is SemanticHeading && w.level == 1),
        );
        expect(h1Semantics.flagsCollection.isHeader, isTrue);
        expect(h1Semantics.headingLevel, 1);

        final h2Semantics = tester.getSemantics(
          find.byWidgetPredicate((w) => w is SemanticHeading && w.level == 2),
        );
        expect(h2Semantics.flagsCollection.isHeader, isTrue);
        expect(h2Semantics.headingLevel, 2);
      } finally {
        handle.dispose();
      }
    });

    testWidgets('ConnectView title exposes header semantics', (tester) async {
      final handle = tester.ensureSemantics();
      final fake = FakeTransport();
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      addTearDown(bloc.close);
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: BlocProvider<ConnectionBloc>.value(
                value: bloc,
                child: const ConnectView(guiCommit: 'aaaaaaa1111'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final headingNode = tester.getSemantics(find.text('连接 SuperAgent 工作台'));
        expect(headingNode.flagsCollection.isHeader, isTrue);
        expect(headingNode.headingLevel, 1);
      } finally {
        handle.dispose();
      }
    });

    testWidgets('StageEmptyCard title exposes header semantics', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _wrapWithTheme(
            const StageEmptyCard(
              icon: LucideIcons.inbox,
              title: '暂无记录',
              description: '创建一个新条目开始使用',
            ),
          ),
        );
        final node = tester.getSemantics(find.text('暂无记录'));
        expect(node.flagsCollection.isHeader, isTrue);
        expect(node.headingLevel, 3);
      } finally {
        handle.dispose();
      }
    });

    testWidgets('SettingsStage section headers expose header semantics', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final fake = FakeTransport();
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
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
      try {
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

        layout.selectSection(NavSection.general);
        await tester.pumpAndSettle();

        final headerNode = tester.getSemantics(find.text('账号与 Hub 连接'));
        expect(headerNode.flagsCollection.isHeader, isTrue);
        expect(headerNode.headingLevel, 2);
      } finally {
        handle.dispose();
      }
    });
  });

  group('Image semantic labels', () {
    testWidgets(
      'MessageImageThumbnails labels thumbnails, marks buttons, and labels fullscreen dialog',
      (tester) async {
        final handle = tester.ensureSemantics();
        final images = [
          ImageAttachmentView.fromBytes(_kSamplePngBytes, 'image/png'),
          ImageAttachmentView.fromBytes(_kSamplePngBytes, 'image/jpeg'),
        ];
        try {
          await tester.pumpWidget(
            _wrapWithTheme(MessageImageThumbnails(images: images)),
          );
          await tester.pumpAndSettle();

          final thumbImages = tester
              .widgetList<Image>(find.byType(Image))
              .toList();
          expect(thumbImages, hasLength(2));
          expect(thumbImages[0].semanticLabel, '图片附件 1/2 (PNG)');
          expect(thumbImages[1].semanticLabel, '图片附件 2/2 (JPEG)');

          final firstThumbKey = Key(
            'shell.messageImage.${images[0].hashCode}.0',
          );
          final thumbSemantics = tester.getSemantics(find.byKey(firstThumbKey));
          expect(thumbSemantics.flagsCollection.isButton, isTrue);
          expect(thumbSemantics.label, contains('图片附件 1/2 (PNG)'));

          await tester.tap(find.byKey(firstThumbKey));
          await tester.pumpAndSettle();

          final dialogImage = tester.widget<Image>(
            find.descendant(
              of: find.byType(InteractiveViewer),
              matching: find.byType(Image),
            ),
          );
          expect(dialogImage.semanticLabel, '图片附件 1/2 (PNG)');
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets('MarkdownMessageBody labels data URI and network images', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _wrapWithTheme(
            SizedBox(
              width: 600,
              child: MarkdownMessageBody(
                data:
                    '![inline]($_kSamplePngDataUri)\n\n![arch](https://example.com/assets/architecture.png)',
              ),
            ),
          ),
        );
        await tester.pump();

        final images = tester.widgetList<Image>(find.byType(Image)).toList();
        expect(images, hasLength(2));
        expect(images[0].semanticLabel, '内嵌图片 (PNG)');
        expect(images[1].semanticLabel, '图片：architecture.png');
      } finally {
        handle.dispose();
      }
    });

    testWidgets(
      'FileBrowserTab image preview labels Image.memory with FsFilePreviewView.name',
      (tester) async {
        final handle = tester.ensureSemantics();
        const projPath = '/Users/alice/Documents/projects/superagent';
        final fake = _ImagePreviewFakeTransport(
          projPath: projPath,
          imageBase64: _kSamplePngBase64,
          imageBytesLen: _kSamplePngBytes.length,
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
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
        try {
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

          await tester.tap(
            find.byKey(const Key('shell.rightDock.addTabButton')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('shell.rightDock.add.files')));
          await tester.pumpAndSettle();

          await tester.tap(find.text('diagram.png'));
          await tester.pumpAndSettle();

          final previewImage = tester.widget<Image>(
            find.descendant(
              of: find.byKey(const Key('shell.fileBrowser.imagePreview')),
              matching: find.byType(Image),
            ),
          );
          expect(previewImage.semanticLabel, '图片预览：diagram.png');
        } finally {
          handle.dispose();
        }
      },
    );
  });

  group('Mermaid diagram semantics', () {
    test(
      'detectMermaidDiagramType identifies common Mermaid diagram types',
      () {
        expect(detectMermaidDiagramType('graph TD\nA --> B'), '流程图');
        expect(detectMermaidDiagramType('flowchart LR\nA --> B'), '流程图');
        expect(
          detectMermaidDiagramType('%% comment\nsequenceDiagram\nA->>B: hi'),
          '时序图',
        );
        expect(detectMermaidDiagramType('classDiagram\nclass A'), '类图');
        expect(detectMermaidDiagramType('stateDiagram-v2\n[*] --> A'), '状态图');
        expect(
          detectMermaidDiagramType('erDiagram\nA ||--o{ B : has'),
          '实体关系图',
        );
        expect(detectMermaidDiagramType('unknownSyntax\nfoo'), '图表');
      },
    );

    testWidgets(
      'inline and fullscreen Mermaid canvases expose image semantics referencing diagram type and source toggle',
      (tester) async {
        final handle = tester.ensureSemantics();
        const source = '''
graph TD
  A[开始] --> B[结束]
''';
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              const SizedBox(
                width: 600,
                child: MermaidCodeBlock(source: source, closed: true),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final inlineCanvas = find.byKey(const Key('markdown.mermaid.canvas'));
          expect(inlineCanvas, findsOneWidget);
          final inlineSemantics = tester.getSemantics(inlineCanvas);
          expect(inlineSemantics.flagsCollection.isImage, isTrue);
          expect(inlineSemantics.label, contains('流程图'));
          expect(inlineSemantics.label, contains('查看源码'));

          await tester.tap(find.byKey(const Key('markdown.mermaid.expand')));
          await tester.pumpAndSettle();

          final fullscreenCanvas = find.byKey(
            const Key('markdown.mermaid.fullscreen.canvas'),
          );
          expect(fullscreenCanvas, findsOneWidget);
          final fullscreenSemantics = tester.getSemantics(fullscreenCanvas);
          expect(fullscreenSemantics.flagsCollection.isImage, isTrue);
          expect(fullscreenSemantics.label, contains('流程图'));
          expect(fullscreenSemantics.label, contains('查看源码'));
        } finally {
          handle.dispose();
        }
      },
    );
  });

  group('Decorative avatars and file icons', () {
    testWidgets(
      'RoleAvatar excludes decorative semantics by default and exposes label when provided',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              Column(
                children: [
                  RoleAvatar(roleName: 'coder', avatar: _kSamplePngDataUri),
                  RoleAvatar(
                    roleName: 'reviewer',
                    avatar: '🔍',
                    semanticLabel: '审查员头像',
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();

          final decorative = find.byKey(const Key('shell.roleAvatar.coder'));
          expect(
            find.ancestor(
              of: decorative,
              matching: find.byType(ExcludeSemantics),
            ),
            findsOneWidget,
          );
          final img = tester.widget<Image>(
            find.descendant(of: decorative, matching: find.byType(Image)),
          );
          expect(img.excludeFromSemantics, isTrue);

          final labeled = find.byWidgetPredicate(
            (w) => w is RoleAvatar && w.semanticLabel == '审查员头像',
          );
          final labeledSemantics = tester.getSemantics(labeled);
          expect(labeledSemantics.flagsCollection.isImage, isTrue);
          expect(labeledSemantics.label, '审查员头像');
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'DefaultAgentAvatar excludes decorative semantics by default and exposes label when provided',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              const Column(
                children: [
                  DefaultAgentAvatar(key: Key('test.defaultAvatar.decorative')),
                  DefaultAgentAvatar(
                    key: Key('test.defaultAvatar.labeled'),
                    semanticLabel: '默认助手头像',
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.descendant(
              of: find.byKey(const Key('test.defaultAvatar.decorative')),
              matching: find.byType(ExcludeSemantics),
            ),
            findsAtLeastNWidgets(1),
          );

          final labeledSemantics = tester.getSemantics(
            find.byKey(const Key('test.defaultAvatar.labeled')),
          );
          expect(labeledSemantics.flagsCollection.isImage, isTrue);
          expect(labeledSemantics.label, '默认助手头像');
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'PersonSourceAvatar excludes decorative semantics by default and exposes label when provided',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              SourceDisplayScope(
                sources: {
                  'slack': SourceDisplayMeta(
                    source: 'slack',
                    label: 'Slack',
                    avatar: _kSamplePngDataUri,
                    humanChannel: true,
                  ),
                },
                child: const Column(
                  children: [
                    PersonSourceAvatar(
                      key: Key('test.personAvatar.decorative'),
                      source: 'slack',
                    ),
                    PersonSourceAvatar(
                      key: Key('test.personAvatar.labeled'),
                      source: 'slack',
                      semanticLabel: 'Slack 来源头像',
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final decorative = find.byKey(
            const Key('test.personAvatar.decorative'),
          );
          expect(
            find.descendant(
              of: decorative,
              matching: find.byType(ExcludeSemantics),
            ),
            findsOneWidget,
          );
          final decorativeTooltip = tester.widget<Tooltip>(
            find.descendant(of: decorative, matching: find.byType(Tooltip)),
          );
          expect(decorativeTooltip.excludeFromSemantics, isTrue);
          final decorativeImg = tester.widget<Image>(
            find.descendant(of: decorative, matching: find.byType(Image)),
          );
          expect(decorativeImg.excludeFromSemantics, isTrue);

          final labeledSemantics = tester.getSemantics(
            find.descendant(
              of: find.byKey(const Key('test.personAvatar.labeled')),
              matching: find.byType(SourceAvatarBadge),
            ),
          );
          expect(labeledSemantics.flagsCollection.isImage, isTrue);
          expect(labeledSemantics.label, 'Slack 来源头像');
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'FileTypeIcon excludes decorative semantics by default and exposes label when provided',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              const Column(
                children: [
                  FileTypeIcon(
                    key: Key('test.fileIcon.decorative'),
                    fileName: 'main.dart',
                    size: 16,
                    fallbackColor: Colors.grey,
                  ),
                  FileTypeIcon(
                    key: Key('test.fileIcon.labeled'),
                    fileName: 'schema.proto',
                    size: 16,
                    fallbackColor: Colors.grey,
                    semanticLabel: 'Protobuf 文件图标',
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.descendant(
              of: find.byKey(const Key('test.fileIcon.decorative')),
              matching: find.byType(ExcludeSemantics),
            ),
            findsOneWidget,
          );

          final labeledSemantics = tester.getSemantics(
            find.byKey(const Key('test.fileIcon.labeled')),
          );
          expect(labeledSemantics.flagsCollection.isImage, isTrue);
          expect(labeledSemantics.label, 'Protobuf 文件图标');
        } finally {
          handle.dispose();
        }
      },
    );
  });

  group('Form control and disclosure/tab/tree semantics', () {
    testWidgets(
      'MarkdownMessageBody read-only task-list items expose merged task status labels',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              const SizedBox(
                width: 600,
                child: MarkdownMessageBody(data: '- [x] 完成无障碍迁移\n- [ ] 补充回归测试'),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.bySemanticsLabel(RegExp(r'已完成任务')), findsOneWidget);
          expect(find.bySemanticsLabel(RegExp(r'未完成任务')), findsOneWidget);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'QuestionContextBlock settled disclosure toggle exposes button and expanded state transitions',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              const SizedBox(
                width: 500,
                child: QuestionContextBlock(
                  questionId: 'q-1',
                  contextMarkdown: '这是一段背景说明。',
                  settled: true,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final toggleFinder = find.byKey(
            const Key('shell.questionCard.contextToggle.q-1'),
          );
          final collapsedNode = tester.getSemantics(toggleFinder);
          expect(collapsedNode.flagsCollection.isButton, isTrue);
          expect(collapsedNode.flagsCollection.isExpanded, Tristate.isFalse);

          await tester.tap(toggleFinder);
          await tester.pumpAndSettle();

          final expandedNode = tester.getSemantics(toggleFinder);
          expect(expandedNode.flagsCollection.isButton, isTrue);
          expect(expandedNode.flagsCollection.isExpanded, Tristate.isTrue);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'McpAdvancedSettingsSection disclosure toggle exposes button and expanded state',
      (tester) async {
        final handle = tester.ensureSemantics();
        final allowedCtrl = TextEditingController();
        final blockedCtrl = TextEditingController();
        final timeoutCtrl = TextEditingController();
        addTearDown(() {
          allowedCtrl.dispose();
          blockedCtrl.dispose();
          timeoutCtrl.dispose();
        });
        var expanded = false;
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              SizedBox(
                width: 480,
                child: StatefulBuilder(
                  builder: (context, setState) => McpAdvancedSettingsSection(
                    keyPrefix: 'test.mcp',
                    expanded: expanded,
                    onToggle: () => setState(() => expanded = !expanded),
                    allowedToolsCtrl: allowedCtrl,
                    blockedToolsCtrl: blockedCtrl,
                    timeoutCtrl: timeoutCtrl,
                    onFieldChanged: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final toggleFinder = find.byKey(const Key('test.mcp.advancedToggle'));
          final beforeNode = tester.getSemantics(toggleFinder);
          expect(beforeNode.flagsCollection.isButton, isTrue);
          expect(beforeNode.flagsCollection.isExpanded, Tristate.isFalse);

          await tester.tap(toggleFinder);
          await tester.pumpAndSettle();

          final afterNode = tester.getSemantics(toggleFinder);
          expect(afterNode.flagsCollection.isButton, isTrue);
          expect(afterNode.flagsCollection.isExpanded, Tristate.isTrue);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'RightDockPane tab and FileBrowserTab rows expose button, selected, and expanded semantics',
      (tester) async {
        final handle = tester.ensureSemantics();
        const projPath = '/Users/alice/Documents/projects/superagent';
        final fake = _TreeSemanticsFakeTransport(projPath: projPath);
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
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
        try {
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
          layout.setRightInspectorWidth(640);
          await tester.pumpAndSettle();

          // Open a files tab in the right dock.
          await tester.tap(
            find.byKey(const Key('shell.rightDock.addTabButton')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('shell.rightDock.add.files')));
          await tester.pumpAndSettle();

          // Active dock tab exposes button + selected semantics.
          final activeTabId = dock.state.activeTabId;
          final tabFinder = find.byKey(Key('shell.rightDock.tab.$activeTabId'));
          final tabNode = tester.getSemantics(tabFinder);
          expect(tabNode.flagsCollection.isButton, isTrue);
          expect(tabNode.flagsCollection.isSelected, Tristate.isTrue);

          // Search input exposes programmatic label.
          final searchNode = tester.getSemantics(
            find.byKey(const Key('shell.fileBrowser.searchField')),
          );
          expect(searchNode.label, contains('搜索文件名'));

          // Directory row exposes button + expanded state toggling on tap.
          final dirFinder = find.byKey(const Key('shell.fileBrowser.dir.lib'));
          final dirBefore = tester.getSemantics(dirFinder);
          expect(dirBefore.flagsCollection.isButton, isTrue);
          expect(dirBefore.flagsCollection.isExpanded, Tristate.isFalse);

          await tester.tap(dirFinder);
          await tester.pumpAndSettle();
          final dirAfter = tester.getSemantics(dirFinder);
          expect(dirAfter.flagsCollection.isExpanded, Tristate.isTrue);

          // File row exposes button + selected state toggling on tap.
          final fileFinder = find.byKey(
            const Key('shell.fileBrowser.file.README.md'),
          );
          final fileBefore = tester.getSemantics(fileFinder);
          expect(fileBefore.flagsCollection.isButton, isTrue);
          expect(fileBefore.flagsCollection.isSelected, Tristate.isFalse);

          await tester.tap(fileFinder);
          await tester.pumpAndSettle();
          final fileAfter = tester.getSemantics(fileFinder);
          expect(fileAfter.flagsCollection.isSelected, Tristate.isTrue);
        } finally {
          handle.dispose();
        }
      },
    );
  });

  group('Web semantics, context menu scoping, and PWA manifest', () {
    tearDown(WebContextMenuScope.debugResetForTesting);

    testWidgets(
      'ensureWebSemanticsIfNeeded enables semantics only when isWeb is true',
      (tester) async {
        expect(app_main.ensureWebSemanticsIfNeeded(isWeb: false), isNull);

        final handle = app_main.ensureWebSemanticsIfNeeded(isWeb: true);
        expect(handle, isNotNull);
        try {
          expect(SemanticsBinding.instance.semanticsEnabled, isTrue);
        } finally {
          handle!.dispose();
        }
      },
    );

    testWidgets(
      'WebContextMenuScope toggles suppression on enter, overlapping hover, exit, and dispose',
      (tester) async {
        final calls = <String>[];
        WebContextMenuScope.debugDisableContextMenuOverride = () async {
          calls.add('disable');
        };
        WebContextMenuScope.debugEnableContextMenuOverride = () async {
          calls.add('enable');
        };

        await tester.pumpWidget(
          _wrapWithTheme(
            const Padding(
              padding: EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  WebContextMenuScope(
                    enabled: true,
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: WebContextMenuScope(
                        enabled: true,
                        child: SizedBox(
                          key: Key('test.webContextMenu.inner'),
                          width: 120,
                          height: 40,
                          child: Text('Inner'),
                        ),
                      ),
                    ),
                  ),
                  WebContextMenuScope(
                    enabled: true,
                    child: SizedBox(
                      key: Key('test.webContextMenu.rowB'),
                      width: 152,
                      height: 40,
                      child: Text('Row B'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        final pointer = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(pointer.removePointer);

        await pointer.addPointer(location: const Offset(500, 500));
        await tester.pump();
        expect(calls, isEmpty);
        expect(WebContextMenuScope.debugActiveHoverCount, 0);

        // Enter outer scope only (top padding edge): 0 -> 1 disables menu.
        final innerRect = tester.getRect(
          find.byKey(const Key('test.webContextMenu.inner')),
        );
        await pointer.moveTo(Offset(innerRect.left, innerRect.top - 8));
        await tester.pump();
        expect(calls, ['disable']);
        expect(WebContextMenuScope.debugActiveHoverCount, 1);

        // Move into nested inner scope: 1 -> 2, no duplicate disable.
        await pointer.moveTo(innerRect.center);
        await tester.pump();
        expect(calls, ['disable']);
        expect(WebContextMenuScope.debugActiveHoverCount, 2);

        // Move back to outer padding only: 2 -> 1, still disabled.
        await pointer.moveTo(Offset(innerRect.left, innerRect.top - 8));
        await tester.pump();
        expect(calls, ['disable']);
        expect(WebContextMenuScope.debugActiveHoverCount, 1);

        // Move directly to adjacent Row B: remains suppressed (count 1).
        await pointer.moveTo(
          tester.getCenter(find.byKey(const Key('test.webContextMenu.rowB'))),
        );
        await tester.pump();
        expect(WebContextMenuScope.debugActiveHoverCount, 1);

        // Exit all scopes: 1 -> 0 re-enables browser context menu.
        await pointer.moveTo(const Offset(500, 500));
        await tester.pump();
        expect(calls.last, 'enable');
        expect(WebContextMenuScope.debugActiveHoverCount, 0);

        // Re-enter Row B and unmount while hovered: dispose must re-enable.
        calls.clear();
        await pointer.moveTo(
          tester.getCenter(find.byKey(const Key('test.webContextMenu.rowB'))),
        );
        await tester.pump();
        expect(calls, ['disable']);
        expect(WebContextMenuScope.debugActiveHoverCount, 1);

        await tester.pumpWidget(_wrapWithTheme(const SizedBox.shrink()));
        await tester.pump();
        expect(calls, ['disable', 'enable']);
        expect(WebContextMenuScope.debugActiveHoverCount, 0);
      },
    );

    testWidgets('WebContextMenuScope is a no-op when disabled', (tester) async {
      final calls = <String>[];
      WebContextMenuScope.debugDisableContextMenuOverride = () async {
        calls.add('disable');
      };
      WebContextMenuScope.debugEnableContextMenuOverride = () async {
        calls.add('enable');
      };

      await tester.pumpWidget(
        _wrapWithTheme(
          const WebContextMenuScope(
            enabled: false,
            child: SizedBox(
              key: Key('test.webContextMenu.disabled'),
              width: 200,
              height: 40,
              child: Text('Disabled Scope'),
            ),
          ),
        ),
      );

      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(pointer.removePointer);
      await pointer.addPointer(location: Offset.zero);
      await pointer.moveTo(
        tester.getCenter(find.byKey(const Key('test.webContextMenu.disabled'))),
      );
      await tester.pump();

      expect(calls, isEmpty);
      expect(WebContextMenuScope.debugActiveHoverCount, 0);
    });

    test('web/manifest.json does not lock display orientation', () {
      final manifestFile = File('web/manifest.json');
      expect(manifestFile.existsSync(), isTrue);
      final manifest =
          jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;
      final orientation = manifest['orientation'] as String?;

      expect(
        orientation,
        'any',
        reason: 'PWA manifest must not lock orientation to portrait/landscape (WCAG 2.2 SC 1.3.4)',
      );
    });
  });
}

class _TreeSemanticsFakeTransport extends FakeTransport {
  final String projPath;

  _TreeSemanticsFakeTransport({required this.projPath})
    : super(
        initialProjects: [
          ProjectView(name: 'superagent', kind: 'local', path: projPath),
        ],
      ) {
    filePreviews['$projPath/README.md'] = FsFilePreviewView(
      path: '$projPath/README.md',
      name: 'README.md',
      kind: 'markdown',
      encoding: 'utf8',
      mime: 'text/markdown',
      content: '# SuperAgent',
      sizeBytes: 12,
    );
  }

  @override
  Future<FsListingView> listFsEntries({
    String? path,
    bool showHidden = false,
  }) async {
    if (path == '$projPath/lib') {
      return FsListingView(
        path: '$projPath/lib',
        home: '/Users/alice',
        parent: projPath,
        isGit: true,
        entries: [
          FsEntryView(
            name: 'main.dart',
            path: '$projPath/lib/main.dart',
            kind: 'file',
            sizeBytes: 42,
          ),
        ],
      );
    }
    return FsListingView(
      path: projPath,
      home: '/Users/alice',
      parent: '/Users/alice/Documents/projects',
      isGit: true,
      entries: [
        FsEntryView(name: 'lib', path: '$projPath/lib', kind: 'dir'),
        FsEntryView(
          name: 'README.md',
          path: '$projPath/README.md',
          kind: 'file',
          sizeBytes: 12,
        ),
      ],
    );
  }
}

class _ImagePreviewFakeTransport extends FakeTransport {
  final String projPath;

  _ImagePreviewFakeTransport({
    required this.projPath,
    required String imageBase64,
    required int imageBytesLen,
  }) : super(
         initialProjects: [
           ProjectView(name: 'superagent', kind: 'local', path: projPath),
         ],
       ) {
    filePreviews['$projPath/diagram.png'] = FsFilePreviewView(
      path: '$projPath/diagram.png',
      name: 'diagram.png',
      kind: 'image',
      encoding: 'base64',
      mime: 'image/png',
      content: imageBase64,
      sizeBytes: imageBytesLen,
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
          name: 'diagram.png',
          path: '$projPath/diagram.png',
          kind: 'file',
          sizeBytes: 68,
        ),
      ],
    );
  }
}
