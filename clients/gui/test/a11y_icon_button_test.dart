import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/core/widgets/app_tooltip.dart';
import 'package:superagent_gui/core/widgets/copy_button.dart';
import 'package:superagent_gui/core/widgets/mermaid_code_block.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/shell/ui/chrome/banners.dart';

Widget _wrapForui(Widget child) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [AppVisualTokens.light],
    ),
    home: FTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

void main() {
  group('AppTooltip semantics', () {
    testWidgets(
      'emits Semantics(tooltip:) when excludeFromSemantics is false',
      (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          _wrapForui(
            const AppTooltip(
              message: '查看帮助',
              child: Icon(FLucideIcons.info, size: 14),
            ),
          ),
        );

        final node = tester.getSemantics(find.byType(AppTooltip));
        expect(node.tooltip, '查看帮助');
        handle.dispose();
      },
    );

    testWidgets('omits tooltip semantics when excludeFromSemantics is true', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _wrapForui(
          const AppTooltip(
            message: '查看帮助',
            excludeFromSemantics: true,
            child: Icon(FLucideIcons.info, size: 14),
          ),
        ),
      );

      final node = tester.getSemantics(find.byType(AppTooltip));
      expect(node.tooltip, isEmpty);
      handle.dispose();
    });

    testWidgets('omits tooltip semantics when message is empty', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _wrapForui(
          const AppTooltip(
            message: '   ',
            child: Icon(FLucideIcons.info, size: 14),
          ),
        ),
      );

      final node = tester.getSemantics(find.byType(AppTooltip));
      expect(node.tooltip, isEmpty);
      handle.dispose();
    });

    testWidgets(
      'preserves visible text label on text-labeled FButton without duplicating label',
      (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          _wrapForui(
            AppTooltip(
              message: '查看工作区设置',
              child: FButton(onPress: () {}, child: const Text('设置')),
            ),
          ),
        );

        expect(find.bySemanticsLabel('设置'), findsOneWidget);
        expect(tester.getSemantics(find.byType(AppTooltip)).tooltip, '查看工作区设置');
        handle.dispose();
      },
    );
  });

  group('AppIconButton semantics', () {
    test('asserts non-empty semanticLabel in debug mode', () {
      expect(
        () => AppIconButton(
          semanticLabel: '',
          onPress: () {},
          child: const Icon(FLucideIcons.x),
        ),
        throwsAssertionError,
      );
      expect(
        () => AppIconButton(
          semanticLabel: '   ',
          onPress: () {},
          child: const Icon(FLucideIcons.x),
        ),
        throwsAssertionError,
      );
    });

    testWidgets(
      'exposes semanticLabel, button role, enabled state, and avoids duplicate tooltip',
      (tester) async {
        final handle = tester.ensureSemantics();
        var pressed = false;
        await tester.pumpWidget(
          _wrapForui(
            AppIconButton(
              key: const Key('test.iconButton'),
              semanticLabel: '关闭面板',
              onPress: () => pressed = true,
              child: const Icon(FLucideIcons.x, size: 14),
            ),
          ),
        );

        expect(find.bySemanticsLabel('关闭面板'), findsOneWidget);
        expect(
          tester.getSemantics(find.byKey(const Key('test.iconButton'))),
          matchesSemantics(
            label: '关闭面板',
            tooltip: '',
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            hasSelectedState: true,
            hasTapAction: true,
            hasLongPressAction: true,
            hasFocusAction: true,
            isFocusable: true,
          ),
        );

        await tester.tap(find.bySemanticsLabel('关闭面板'));
        await tester.pumpAndSettle();
        expect(pressed, isTrue);
        handle.dispose();
      },
    );

    testWidgets('exposes disabled state when onPress is null', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _wrapForui(
          AppIconButton(
            key: const Key('test.disabledIconButton'),
            semanticLabel: '上一题',
            onPress: null,
            child: const Icon(FLucideIcons.chevronLeft, size: 13),
          ),
        ),
      );

      expect(find.bySemanticsLabel('上一题'), findsOneWidget);
      expect(
        tester.getSemantics(find.byKey(const Key('test.disabledIconButton'))),
        matchesSemantics(
          label: '上一题',
          tooltip: '',
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          hasSelectedState: true,
          hasLongPressAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('supports custom tooltip without double announcement', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _wrapForui(
          AppIconButton(
            key: const Key('test.customTooltipButton'),
            semanticLabel: '打开关联文件',
            tooltip: '在右侧面板打开 report.md',
            onPress: () {},
            child: const Icon(FLucideIcons.folderOpen, size: 13),
          ),
        ),
      );

      final node = tester.getSemantics(
        find.byKey(const Key('test.customTooltipButton')),
      );
      expect(node.label, '打开关联文件');
      expect(node.tooltip, isEmpty);
      final tooltip = tester.widget<AppTooltip>(find.byType(AppTooltip));
      expect(tooltip.message, '在右侧面板打开 report.md');
      expect(tooltip.excludeFromSemantics, isTrue);
      handle.dispose();
    });

    testWidgets('omits AppTooltip when showTooltip is false', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _wrapForui(
          AppIconButton(
            key: const Key('test.noTooltipButton'),
            semanticLabel: '关闭',
            showTooltip: false,
            onPress: () {},
            child: const Icon(FLucideIcons.x, size: 14),
          ),
        ),
      );

      expect(find.byType(AppTooltip), findsNothing);
      expect(find.bySemanticsLabel('关闭'), findsOneWidget);
      handle.dispose();
    });
  });

  group('Migrated widgets expose accessible names', () {
    testWidgets('CopyButton exposes 复制内容 and updates to 已复制 on tap', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_wrapForui(const CopyButton(text: 'hello')));

      expect(find.bySemanticsLabel('复制内容'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('复制内容'));
      await tester.pump();
      expect(find.bySemanticsLabel('已复制'), findsOneWidget);
      // Let the 2-second revert timer finish cleanly.
      await tester.pump(const Duration(seconds: 3));
      expect(find.bySemanticsLabel('复制内容'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('ErrorNotificationBanner dismiss button exposes 关闭错误提示', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final bloc = ConnectionBloc();
      addTearDown(bloc.close);

      await tester.pumpWidget(
        BlocProvider<ConnectionBloc>.value(
          value: bloc,
          child: _wrapForui(const ErrorNotificationBanner(message: '连接失败')),
        ),
      );

      expect(find.bySemanticsLabel('关闭错误提示'), findsOneWidget);
      final node = tester.getSemantics(
        find.byKey(const Key('shell.errorBanner.dismiss')),
      );
      expect(node.label, '关闭错误提示');
      expect(node.tooltip, isEmpty);
      handle.dispose();
    });

    testWidgets(
      'MermaidCodeBlock controls expose accessible labels without double tooltip',
      (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          _wrapForui(
            const SizedBox(
              width: 500,
              child: MermaidCodeBlock(
                source: 'graph TD\n  A[Start] --> B[End]',
                closed: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.bySemanticsLabel('复制代码'), findsOneWidget);
        final copyNode = tester.getSemantics(
          find.byKey(const Key('markdown.mermaid.copy')),
        );
        expect(copyNode.label, '复制代码');
        expect(copyNode.tooltip, isEmpty);
        handle.dispose();
      },
    );
  });
}
