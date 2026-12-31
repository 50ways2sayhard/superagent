import 'dart:ui' show Tristate;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/search/structured_search_query.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/core/widgets/app_tooltip.dart';
import 'package:superagent_gui/core/widgets/copy_button.dart';
import 'package:superagent_gui/core/widgets/mermaid_code_block.dart';
import 'package:superagent_gui/core/widgets/structured_search_bar.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/child_report_receipt_tile.dart';
import 'package:superagent_gui/features/shell/ui/chrome/banners.dart';
import 'package:superagent_ui/superagent_ui.dart';

Widget _wrapForui(Widget child) {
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
              child: Icon(LucideIcons.info, size: 14),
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
            child: Icon(LucideIcons.info, size: 14),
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
            child: Icon(LucideIcons.info, size: 14),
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
              child: SaButton.custom(onPressed: () {}, child: const Text('设置')),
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
          child: const Icon(LucideIcons.x),
        ),
        throwsAssertionError,
      );
      expect(
        () => AppIconButton(
          semanticLabel: '   ',
          onPress: () {},
          child: const Icon(LucideIcons.x),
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
              child: const Icon(LucideIcons.x, size: 14),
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
            child: const Icon(LucideIcons.chevronLeft, size: 13),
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
            child: const Icon(LucideIcons.folderOpen, size: 13),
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
            child: const Icon(LucideIcons.x, size: 14),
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

    testWidgets(
      'StructuredSearchBar exposes semantic labels on search field, clear, filter toggle, and chip remove buttons',
      (tester) async {
        final handle = tester.ensureSemantics();
        var latestQuery = 'status:open';
        final schema = StructuredSearchSchema(
          qualifiers: const [
            StructuredQualifierSpec(
              key: 'status',
              label: '状态',
              description: '按状态筛选',
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapForui(
            SizedBox(
              width: 480,
              child: StatefulBuilder(
                builder: (context, setState) => StructuredSearchBar(
                  query: latestQuery,
                  schema: schema,
                  facets: const StructuredSearchFacets(),
                  fieldKey: const Key('test.search.field'),
                  clearButtonKey: const Key('test.search.clear'),
                  filterToggleKey: const Key('test.search.filterToggle'),
                  onQueryChanged: (q) => setState(() => latestQuery = q),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final clearNode = tester.getSemantics(
          find.byKey(const Key('test.search.clear')),
        );
        expect(clearNode.label, '清空搜索与筛选');
        expect(clearNode.tooltip, isEmpty);
        expect(clearNode.flagsCollection.isButton, isTrue);

        final filterNode = tester.getSemantics(
          find.byKey(const Key('test.search.filterToggle')),
        );
        expect(filterNode.label, '筛选条件');
        expect(filterNode.tooltip, isEmpty);
        expect(filterNode.flagsCollection.isButton, isTrue);

        final chipRemoveNode = tester.getSemantics(
          find.byKey(const Key('structuredSearch.chip.status:open.remove')),
        );
        expect(chipRemoveNode.label, contains('移除筛选'));
        expect(chipRemoveNode.tooltip, isEmpty);
        expect(chipRemoveNode.flagsCollection.isButton, isTrue);

        expect(find.bySemanticsLabel(RegExp(r'搜索或输入筛选条件')), findsWidgets);
        handle.dispose();
      },
    );

    testWidgets(
      'ChildReportReceiptTile exposes expandable toggle and accessible ticket chip button',
      (tester) async {
        final handle = tester.ensureSemantics();
        var openedTicket = false;
        final item = const ConversationItemView(
          id: 42,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: '77',
          status: 'done',
          text: '子工单完整报告内容',
          at: 1700000000,
        );

        await tester.pumpWidget(
          _wrapForui(
            SizedBox(
              width: 520,
              child: ChildReportReceiptTile(
                item: item,
                onOpenTicket: () => openedTicket = true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final toggleFinder = find.byKey(
          const Key('shell.conversation.childReport.toggle.42'),
        );
        final beforeNode = tester.getSemantics(toggleFinder);
        expect(beforeNode.flagsCollection.isButton, isTrue);
        expect(beforeNode.flagsCollection.isExpanded, Tristate.isFalse);

        final ticketChipFinder = find.byKey(
          const Key('plans.detail.conversation.ticketChip.42'),
        );
        final ticketNode = tester.getSemantics(ticketChipFinder);
        expect(ticketNode.label, '查看工单详情');
        expect(ticketNode.tooltip, isEmpty);
        expect(ticketNode.flagsCollection.isButton, isTrue);

        await tester.tap(ticketChipFinder);
        await tester.pumpAndSettle();
        expect(openedTicket, isTrue);

        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        final afterNode = tester.getSemantics(toggleFinder);
        expect(afterNode.flagsCollection.isExpanded, Tristate.isTrue);

        handle.dispose();
      },
    );
  });

  group('AppIconButton.compact semantics', () {
    test('asserts non-empty semanticLabel in debug mode', () {
      expect(
        () => AppIconButton.compact(
          semanticLabel: '',
          onPress: () {},
          child: const Icon(LucideIcons.x, size: 12),
        ),
        throwsAssertionError,
      );
      expect(
        () => AppIconButton.compact(
          semanticLabel: '  ',
          onPress: () {},
          child: const Icon(LucideIcons.x, size: 12),
        ),
        throwsAssertionError,
      );
    });

    testWidgets(
      'exposes semanticLabel, button role, enabled/expanded/selected states, >=24px hit target, and empty tooltip semantics',
      (tester) async {
        final handle = tester.ensureSemantics();
        var tapped = false;
        await tester.pumpWidget(
          _wrapForui(
            AppIconButton.compact(
              key: const Key('test.compactButton'),
              semanticLabel: '展开筛选',
              tooltip: '展开高级筛选条件',
              expanded: false,
              selected: true,
              onPress: () => tapped = true,
              child: const Icon(LucideIcons.slidersHorizontal, size: 13),
            ),
          ),
        );

        final finder = find.byKey(const Key('test.compactButton'));
        final node = tester.getSemantics(finder);
        expect(node.label, '展开筛选');
        expect(node.tooltip, isEmpty);
        expect(node.flagsCollection.isButton, isTrue);
        expect(node.flagsCollection.isEnabled, Tristate.isTrue);
        expect(node.flagsCollection.isExpanded, Tristate.isFalse);
        expect(node.flagsCollection.isSelected, Tristate.isTrue);

        final size = tester.getSize(finder);
        expect(size.width, greaterThanOrEqualTo(24));
        expect(size.height, greaterThanOrEqualTo(24));

        final tooltip = tester.widget<AppTooltip>(find.byType(AppTooltip));
        expect(tooltip.message, '展开高级筛选条件');
        expect(tooltip.excludeFromSemantics, isTrue);

        await tester.tap(finder);
        await tester.pumpAndSettle();
        expect(tapped, isTrue);
        handle.dispose();
      },
    );

    testWidgets(
      'exposes disabled state and omits tooltip when showTooltip is false',
      (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          _wrapForui(
            AppIconButton.compact(
              key: const Key('test.compactDisabled'),
              semanticLabel: '返回上一级',
              showTooltip: false,
              onPress: null,
              child: const Icon(LucideIcons.arrowUp, size: 13),
            ),
          ),
        );

        expect(find.byType(AppTooltip), findsNothing);
        final node = tester.getSemantics(
          find.byKey(const Key('test.compactDisabled')),
        );
        expect(node.label, '返回上一级');
        expect(node.flagsCollection.isButton, isTrue);
        expect(node.flagsCollection.isEnabled, Tristate.isFalse);
        handle.dispose();
      },
    );
  });
}
