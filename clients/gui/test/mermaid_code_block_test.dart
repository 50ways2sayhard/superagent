import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:gpt_markdown/custom_widgets/code_field.dart';
import 'package:mermaid_core/mermaid_core.dart' as mermaid_core;
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/markdown_message_body.dart';
import 'package:superagent_gui/core/widgets/mermaid_code_block.dart';

Widget _wrapWithTheme({required AppThemeData fTheme, required Widget child}) {
  return MaterialApp(
    home: AppTheme(
      data: fTheme,
      child: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  setUp(clearMermaidSceneCache);

  group('isMermaidFenceLanguage', () {
    test('matches mermaid fence variants case-insensitively', () {
      expect(isMermaidFenceLanguage('mermaid'), isTrue);
      expect(isMermaidFenceLanguage('MERMAID'), isTrue);
      expect(isMermaidFenceLanguage('Mermaid'), isTrue);
      expect(isMermaidFenceLanguage('  mermaid title="arch" '), isTrue);
    });

    test('rejects empty and non-mermaid languages', () {
      expect(isMermaidFenceLanguage(''), isFalse);
      expect(isMermaidFenceLanguage('   '), isFalse);
      expect(isMermaidFenceLanguage('dart'), isFalse);
      expect(isMermaidFenceLanguage('mermaidjs'), isFalse);
      expect(isMermaidFenceLanguage('mmd'), isFalse);
    });
  });

  group('buildMermaidTheme', () {
    test('uses opaque light codeBg surface distinct from canvas with elevated nodes', () {
      final theme = buildMermaidTheme(systemCjkLightDesktopTheme);
      expect(
        theme.background,
        mermaid_core.Color(AppVisualTokens.light.codeBg.toARGB32()),
      );
      expect(
        theme.background,
        isNot(mermaid_core.Color(AppVisualTokens.light.canvas.toARGB32())),
      );
      expect(theme.background.alpha, 255);
      expect(
        theme.edgeLabelBackground,
        mermaid_core.Color(AppVisualTokens.light.codeBg.toARGB32()),
      );
      expect(
        theme.mainBkg,
        mermaid_core.Color(AppVisualTokens.light.elevated.toARGB32()),
      );
      expect(
        theme.textColor,
        mermaid_core.Color(AppVisualTokens.light.textPrimary.toARGB32()),
      );
      expect(theme.fontFamily, contains(systemCjkFontFamily));
    });

    test(
      'uses opaque dark codeBg surface distinct from canvas with card nodes',
      () {
        final theme = buildMermaidTheme(systemCjkDarkDesktopTheme);
        expect(
          theme.background,
          mermaid_core.Color(AppVisualTokens.dark.codeBg.toARGB32()),
        );
        expect(
          theme.background,
          isNot(mermaid_core.Color(AppVisualTokens.dark.canvas.toARGB32())),
        );
        expect(theme.background.alpha, 255);
        expect(
          theme.edgeLabelBackground,
          mermaid_core.Color(AppVisualTokens.dark.codeBg.toARGB32()),
        );
        expect(
          theme.mainBkg,
          mermaid_core.Color(AppVisualTokens.dark.card.toARGB32()),
        );
        expect(
          theme.textColor,
          mermaid_core.Color(AppVisualTokens.dark.textPrimary.toARGB32()),
        );
        expect(theme.fontFamily, contains(systemCjkFontFamily));
      },
    );
  });

  group('MermaidCodeBlock via MarkdownMessageBody', () {
    testWidgets('renders CJK flowchart in both light and dark themes', (
      tester,
    ) async {
      const sample = '''
```mermaid
graph TD
  A[开始请求] --> B{是否通过?}
  B -->|通过| C[发布上线]
```
''';
      for (final fTheme in [
        systemCjkLightDesktopTheme,
        systemCjkDarkDesktopTheme,
      ]) {
        await tester.pumpWidget(
          _wrapWithTheme(
            fTheme: fTheme,
            child: const SizedBox(
              width: 680,
              child: MarkdownMessageBody(data: sample),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(MermaidCodeBlock), findsOneWidget);
        expect(
          find.byKey(const Key('markdown.mermaid.canvas')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('markdown.mermaid.error')), findsNothing);
      }
    });

    testWidgets('renders sequence and state/pie diagrams cleanly', (
      tester,
    ) async {
      const sample = '''
```mermaid
sequenceDiagram
  participant User as 用户
  participant Hub as 控制面
  User->>Hub: 提交工单
  Hub-->>User: 返回 T-101
```

```mermaid
pie title 任务分布
  "进行中" : 4
  "已完成" : 8
```

```mermaid
stateDiagram-v2
  [*] --> Idle
  Idle --> Working : dispatch
  Working --> [*]
```
''';
      await tester.pumpWidget(
        _wrapWithTheme(
          fTheme: systemCjkLightDesktopTheme,
          child: const SizedBox(
            width: 680,
            child: MarkdownMessageBody(data: sample),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(MermaidCodeBlock), findsNWidgets(3));
      expect(
        find.byKey(const Key('markdown.mermaid.canvas')),
        findsNWidgets(3),
      );
      expect(find.byKey(const Key('markdown.mermaid.error')), findsNothing);
    });

    testWidgets('supports uppercase fence tag and tilde fence syntax', (
      tester,
    ) async {
      const sample = '''
```MERMAID
graph LR
  A[Input] --> B[Output]
```

~~~mermaid
graph TD
  X[One] --> Y[Two]
~~~
''';
      await tester.pumpWidget(
        _wrapWithTheme(
          fTheme: systemCjkLightDesktopTheme,
          child: const SizedBox(
            width: 680,
            child: MarkdownMessageBody(data: sample),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('markdown.mermaid.canvas')),
        findsNWidgets(2),
      );
      expect(find.byKey(const Key('markdown.mermaid.error')), findsNothing);
    });

    testWidgets(
      'toggles between diagram and readable non-overlapping source view',
      (tester) async {
        const sample = '''
```mermaid
graph TD
  first_node[第一步]
  second_node[第二步]
  first_node --> second_node
```
''';
        await tester.pumpWidget(
          _wrapWithTheme(
            fTheme: systemCjkLightDesktopTheme,
            child: const SizedBox(
              width: 680,
              child: MarkdownMessageBody(data: sample),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('markdown.mermaid.canvas')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('markdown.mermaid.source')), findsNothing);

        await tester.tap(
          find.byKey(const Key('markdown.mermaid.toggleSource')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('markdown.mermaid.canvas')), findsNothing);
        final sourceFinder = find.byKey(const Key('markdown.mermaid.source'));
        expect(sourceFinder, findsOneWidget);

        final paragraphFinder = find.descendant(
          of: sourceFinder,
          matching: find.byType(RichText),
        );
        final paragraph = tester.renderObject<RenderParagraph>(
          paragraphFinder.evaluate().isNotEmpty
              ? paragraphFinder
              : sourceFinder,
        );
        final plain = paragraph.text.toPlainText();
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: plain.length),
        );
        expect(boxes.length, greaterThanOrEqualTo(3));
        for (var i = 0; i + 1 < 3; i++) {
          final pitch = boxes[i + 1].top - boxes[i].top;
          expect(pitch, greaterThanOrEqualTo(18.0));
          expect(boxes[i].bottom, lessThanOrEqualTo(boxes[i + 1].top));
        }

        await tester.tap(
          find.byKey(const Key('markdown.mermaid.toggleSource')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('markdown.mermaid.canvas')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('markdown.mermaid.source')), findsNothing);
      },
    );

    testWidgets(
      'opens fullscreen viewer with working zoom controls and closes cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const sample = '''
```mermaid
flowchart LR
  A[Start] --> B[Process] --> C[End]
```
''';
        await tester.pumpWidget(
          _wrapWithTheme(
            fTheme: systemCjkLightDesktopTheme,
            child: const SizedBox(
              width: 680,
              child: MarkdownMessageBody(data: sample),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('markdown.mermaid.expand')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(
          find.byKey(const Key('markdown.mermaid.fullscreen.canvas')),
          findsOneWidget,
        );

        String readZoomLabel() => tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(
                  const Key('markdown.mermaid.fullscreen.zoomReset'),
                ),
                matching: find.byType(Text),
              ),
            )
            .data!;

        await tester.tap(
          find.byKey(const Key('markdown.mermaid.fullscreen.zoomReset')),
        );
        await tester.pumpAndSettle();
        expect(readZoomLabel(), '100%');

        await tester.tap(
          find.byKey(const Key('markdown.mermaid.fullscreen.zoomIn')),
        );
        await tester.pumpAndSettle();
        expect(readZoomLabel(), '125%');

        await tester.tap(
          find.byKey(const Key('markdown.mermaid.fullscreen.zoomOut')),
        );
        await tester.pumpAndSettle();
        expect(readZoomLabel(), '100%');

        await tester.tap(
          find.byKey(const Key('markdown.mermaid.fullscreen.zoomFit')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(
          find.byKey(const Key('markdown.mermaid.fullscreen.close')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(InteractiveViewer), findsNothing);
      },
    );

    testWidgets('falls back to error strip and raw source on invalid syntax', (
      tester,
    ) async {
      const sample = '''
```mermaid
not_a_valid_diagram !!! ???
  broken --->
```
''';
      await tester.pumpWidget(
        _wrapWithTheme(
          fTheme: systemCjkLightDesktopTheme,
          child: const SizedBox(
            width: 680,
            child: MarkdownMessageBody(data: sample),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('markdown.mermaid.error')), findsOneWidget);
      expect(find.byKey(const Key('markdown.mermaid.source')), findsOneWidget);
      expect(find.byKey(const Key('markdown.mermaid.expand')), findsNothing);
      expect(find.byKey(const Key('markdown.mermaid.canvas')), findsNothing);
    });

    testWidgets('shows raw source and streaming label when fence is unclosed', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapWithTheme(
          fTheme: systemCjkLightDesktopTheme,
          child: const SizedBox(
            width: 680,
            child: MermaidCodeBlock(source: 'graph TD\n  A -->', closed: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('markdown.mermaid.source')), findsOneWidget);
      expect(find.text('· 接收中'), findsOneWidget);
      expect(find.byKey(const Key('markdown.mermaid.error')), findsNothing);
      expect(find.byKey(const Key('markdown.mermaid.canvas')), findsNothing);
    });

    testWidgets(
      'renders wide horizontal flowchart in narrow viewport without overflow',
      (tester) async {
        const sample = '''
```mermaid
flowchart LR
  A[Node One] --> B[Node Two] --> C[Node Three] --> D[Node Four] --> E[Node Five] --> F[Node Six] --> G[Node Seven] --> H[Node Eight]
```
''';
        await tester.pumpWidget(
          _wrapWithTheme(
            fTheme: systemCjkLightDesktopTheme,
            child: const SizedBox(
              width: 300,
              child: MarkdownMessageBody(data: sample),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const Key('markdown.mermaid.canvas')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'keeps non-mermaid code blocks rendered by CodeField alongside Mermaid',
      (tester) async {
        const sample = '''
```dart
void main() => print('hello');
```

```mermaid
graph LR
  A[Code] --> B[Diagram]
```
''';
        await tester.pumpWidget(
          _wrapWithTheme(
            fTheme: systemCjkLightDesktopTheme,
            child: const SizedBox(
              width: 680,
              child: MarkdownMessageBody(data: sample),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(CodeField), findsOneWidget);
        expect(find.text('dart'), findsOneWidget);
        expect(find.byType(MermaidCodeBlock), findsOneWidget);
        expect(
          find.byKey(const Key('markdown.mermaid.canvas')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'matches code block card surface with foreground hairline border and right-aligned actions',
      (tester) async {
        const sample = '''
```mermaid
graph LR
  A[Start] --> B[End]
```
''';
        await tester.pumpWidget(
          _wrapWithTheme(
            fTheme: systemCjkLightDesktopTheme,
            child: const SizedBox(
              width: 680,
              child: MarkdownMessageBody(data: sample),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final card = tester.widget<DecoratedBox>(
          find.byKey(const Key('markdown.mermaid.card')),
        );
        expect(card.position, DecorationPosition.foreground);
        final decoration = card.decoration as BoxDecoration;
        expect(
          decoration.borderRadius,
          BorderRadius.circular(AppVisualTokens.radiusLg),
        );
        expect(
          decoration.border,
          Border.all(color: AppVisualTokens.light.hairline),
        );

        final fill = tester.widget<ColoredBox>(
          find
              .descendant(
                of: find.byKey(const Key('markdown.mermaid.card')),
                matching: find.byType(ColoredBox),
              )
              .first,
        );
        expect(fill.color, AppVisualTokens.light.codeBg);

        final labelPos = tester.getTopLeft(find.text('mermaid'));
        final togglePos = tester.getTopLeft(
          find.byKey(const Key('markdown.mermaid.toggleSource')),
        );
        final expandPos = tester.getTopLeft(
          find.byKey(const Key('markdown.mermaid.expand')),
        );
        final copyPos = tester.getTopLeft(
          find.byKey(const Key('markdown.mermaid.copy')),
        );
        expect(labelPos.dx, lessThan(200));
        expect(togglePos.dx, greaterThan(500));
        expect(expandPos.dx, greaterThan(500));
        expect(copyPos.dx, greaterThan(500));
      },
    );
  });

  group('flowchart HTML entity and semicolon normalization', () {
    List<String> collectSceneTexts(mermaid_core.RenderScene scene) {
      final out = <String>[];
      void walk(List<mermaid_core.SceneNode> nodes) {
        for (final node in nodes) {
          if (node is mermaid_core.SceneText) {
            out.add(node.text);
          } else if (node is mermaid_core.SceneGroup) {
            walk(node.children);
          }
        }
      }

      walk(scene.nodes);
      return out;
    }

    testWidgets(
      'renders user flowchart with &lt; in pipe edge label and preserves raw source',
      (tester) async {
        const diagram = r'''
flowchart TD
  subgraph Triggers[触发]
    T1[冷启/回前台]
    T2[登录 im-login]
    T3[IM 晚就绪 im-connect]
    T4[Debug 刷新 Token]
  end

  T1 --> AR{AutoResync.trigger}
  T2 --> AR
  T3 --> AR
  T4 --> ENSURE

  AR -->|正在跑| DEF{已登录冷启的 im-*?}
  DEF -->|是| SKIP[skip pending]
  DEF -->|否| PEND[挂 pending]

  AR -->|节流 &lt;30s| LIGHT[reconcile + ensureStartTokens]
  AR -->|可全量| FULL[performResync 清台账全报]

  FULL --> RPT[Core.report]
  LIGHT --> ENSURE[差集补报 start]
  ENSURE --> RPT

  RPT --> INF{同 key inFlight?}
  INF -->|是| AWAIT[共用 Task]
  INF -->|否| GATE{IM 已登录?}

  GATE -->|否| THROW[throw · 不记台账]
  GATE -->|是| DEB[ftDebounce 300/200ms]
  DEB --> SER[serializedWrite]
  SER --> SET[setLiveActivity]
  SET -->|成功| OK[记 reported → 调试页已上报]
  SET -->|失败| RETRY[短退避 · 7009 不当成功]
''';
        const sample = '```mermaid\n$diagram```';

        await tester.pumpWidget(
          _wrapWithTheme(
            fTheme: systemCjkLightDesktopTheme,
            child: const SizedBox(
              width: 800,
              child: MarkdownMessageBody(data: sample),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const Key('markdown.mermaid.canvas')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('markdown.mermaid.error')), findsNothing);

        final rendered = renderMermaidScene(
          diagram,
          buildMermaidTheme(systemCjkLightDesktopTheme),
        );
        expect(rendered.error, isNull);
        expect(rendered.scene, isNotNull);
        final labels = collectSceneTexts(rendered.scene!);
        expect(labels, contains('节流 <30s'));
        expect(
          labels.where((t) => t.contains('&lt;') || t.contains('#lt;')),
          isEmpty,
        );

        await tester.tap(
          find.byKey(const Key('markdown.mermaid.toggleSource')),
        );
        await tester.pumpAndSettle();
        final sourceFinder = find.byKey(const Key('markdown.mermaid.source'));
        final paragraphFinder = find.descendant(
          of: sourceFinder,
          matching: find.byType(RichText),
        );
        final paragraph = tester.renderObject<RenderParagraph>(
          paragraphFinder.evaluate().isNotEmpty
              ? paragraphFinder
              : sourceFinder,
        );
        expect(paragraph.text.toPlainText(), contains('&lt;30s'));
      },
    );

    test('handles hex/decimal entities, literal semicolons, text links, asymmetric nodes, and bare subgraphs', () {
      final theme = buildMermaidTheme(systemCjkLightDesktopTheme);

      final entityCase = renderMermaidScene(
        'flowchart TD\n  A -->|x:&#60;30s &#x3e;0 &amp; &quot;ok&quot;| B',
        theme,
      );
      expect(entityCase.error, isNull);
      expect(
        collectSceneTexts(entityCase.scene!)
            .map((t) => t.replaceAll(RegExp(r'\s+'), ' ').trim()),
        contains('x:<30s >0 & "ok"'),
      );

      final literalSemi = renderMermaidScene(
        'flowchart TD\n  A -->|a; b| B',
        theme,
      );
      expect(literalSemi.error, isNull);
      expect(collectSceneTexts(literalSemi.scene!), contains('a; b'));

      final colonSemi = renderMermaidScene(
        'flowchart TD\n  A -->|x:; y| B',
        theme,
      );
      expect(colonSemi.error, isNull);
      expect(collectSceneTexts(colonSemi.scene!), contains('x:; y'));

      final textLink = renderMermaidScene(
        'flowchart TD\n  A -- &lt;30s --> B',
        theme,
      );
      expect(textLink.error, isNull);
      expect(collectSceneTexts(textLink.scene!), contains('<30s'));

      final asymmetric = renderMermaidScene(
        'flowchart TD\n  A>节流 &lt;30s] --> B',
        theme,
      );
      expect(asymmetric.error, isNull);
      expect(collectSceneTexts(asymmetric.scene!), contains('节流 <30s'));

      final bareSubgraph = renderMermaidScene(
        'flowchart TD\n  subgraph 触发 &lt;30s\n    A[1]\n  end',
        theme,
      );
      expect(bareSubgraph.error, isNull);
      expect(collectSceneTexts(bareSubgraph.scene!), contains('触发 <30s'));
    });

    test('preserves frontmatter, directives, style colors, multi-statements, and parallel edges', () {
      final theme = buildMermaidTheme(systemCjkLightDesktopTheme);
      const src = '''
---
config:
  layout: dagre
---
%%{init: {"theme": "default"}}%%
flowchart TD
  A[Start] & B[Alt] -->|&lt;30s| C[End]; C --> D[Done]
  style A fill:#123;
''';
      final normalized = normalizeMermaidSourceForRender(src);
      expect(normalized, startsWith('---\nconfig:\n  layout: dagre\n---\n'));
      expect(normalized, contains('%%{init: {"theme": "default"}}%%'));
      expect(normalized, contains('A[Start] & B[Alt]'));
      expect(normalized, contains('style A fill:#123;'));
      expect(normalized, contains('C[End]; C --> D[Done]'));

      final rendered = renderMermaidScene(src, theme);
      expect(rendered.error, isNull);
      expect(collectSceneTexts(rendered.scene!), contains('<30s'));
    });

    test('leaves non-flowchart diagrams untouched', () {
      const seq = 'sequenceDiagram\n  A->>B: 节流 &lt;30s';
      expect(normalizeMermaidSourceForRender(seq), equals(seq));
    });
  });
}
