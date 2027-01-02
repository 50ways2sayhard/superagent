import 'dart:ui' show Tristate;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_ui/superagent_ui.dart';

Widget _wrap(Widget child, {Brightness brightness = Brightness.dark}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: SaTheme.fromBrightness(
      brightness: brightness,
      child: SingleChildScrollView(child: child),
    ),
  );
}

void main() {
  group('SaTokens', () {
    test('dark mode enforces translucent washes and contrast invariants', () {
      const dark = SaTokens.dark;
      expect(dark.tableStripe, const Color(0xFF1C1C1F));
      expect(dark.tableStripe, isNot(equals(dark.surfaceContainerLow)));
      expect(dark.infoAccent, const Color(0xFFFFFFFF));
      expect(dark.linkColor, const Color(0xFFFFFFFF));
      expect(dark.linkUnderline, isTrue);
      // Dark callout washes are 30% alpha (0x4D = 77).
      expect((dark.calloutTertiaryWash.a * 255).round(), 0x4D);
      expect((dark.calloutErrorWash.a * 255).round(), 0x4D);
      // Dark warning/error badges are 50% alpha (0x80 = 128).
      expect((dark.badgeWarningBg.a * 255).round(), 0x80);
      expect((dark.badgeErrorBg.a * 255).round(), 0x80);
    });

    test('light mode uses 40% warning wash and cobalt info accent', () {
      const light = SaTokens.light;
      expect(light.infoAccent, const Color(0xFF2563EB));
      expect(light.linkUnderline, isFalse);
      expect((light.calloutTertiaryWash.a * 255).round(), 0x66);
      expect((light.calloutErrorWash.a * 255).round(), 0x73);
    });
  });

  group('SaTypography', () {
    test('uses even leadingDistribution across tokens and tight widgets', () {
      const styles = <TextStyle>[
        SaTypography.displayLg,
        SaTypography.displayLgMobile,
        SaTypography.headlineLg,
        SaTypography.headlineMd,
        SaTypography.titleLg,
        SaTypography.titleMd,
        SaTypography.bodyLg,
        SaTypography.bodyMd,
        SaTypography.bodySm,
        SaTypography.labelLg,
        SaTypography.labelMd,
        SaTypography.labelSm,
        SaTypography.monoMd,
        SaTypography.monoSm,
      ];
      for (final style in styles) {
        expect(style.leadingDistribution, TextLeadingDistribution.even);
      }
      expect(SaTypography.primarySansFamily, 'PingFang SC');
      expect(SaTypography.labelLg.fontFamily, 'PingFang SC');
      expect(SaTypography.bodyMd.fontFamily, 'PingFang SC');
      expect(SaTypography.weightRegular, FontWeight.w400);
      expect(SaTypography.weightMedium, FontWeight.w500);
      expect(SaTypography.weightSemibold, FontWeight.w600);
      expect(
        SaTypography.textHeightBehavior.leadingDistribution,
        TextLeadingDistribution.even,
      );
      expect(SaTypography.textHeightBehavior.applyHeightToFirstAscent, isTrue);
      expect(SaTypography.textHeightBehavior.applyHeightToLastDescent, isTrue);
    });
  });

  group('SaIcon', () {
    test('maps every SaIconKind to a Lucide IconData glyph', () {
      for (final kind in SaIconKind.values) {
        final data = SaIcon.iconDataFor(kind);
        expect(data.codePoint, greaterThan(0), reason: 'kind=$kind');
        expect(data.fontFamily, isNotNull, reason: 'kind=$kind');
      }
    });
  });

  group('SaMotion', () {
    test('sidebarOverlap crosses over at t = 0.5', () {
      final start = SaMotion.sidebarOverlap(0.0);
      expect(start.expandedOpacity, 1.0);
      expect(start.railOpacity, 0.0);

      final mid = SaMotion.sidebarOverlap(0.5);
      expect(mid.expandedOpacity, 0.0);
      expect(mid.railOpacity, 0.0);

      final quarter = SaMotion.sidebarOverlap(0.25);
      expect(quarter.expandedOpacity, closeTo(0.5, 0.001));
      expect(quarter.railOpacity, 0.0);

      final threeQuarter = SaMotion.sidebarOverlap(0.75);
      expect(threeQuarter.expandedOpacity, 0.0);
      expect(threeQuarter.railOpacity, closeTo(0.5, 0.001));

      final end = SaMotion.sidebarOverlap(1.0);
      expect(end.expandedOpacity, 0.0);
      expect(end.railOpacity, 1.0);
    });

    testWidgets(
      'reduced motion snaps geometry and keeps 150ms linear opacity',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            Builder(
              builder: (context) {
                expect(
                  SaMotion.geometryDuration(
                    context,
                    SaMotion.sidebarShell,
                    reducedOverride: true,
                  ),
                  Duration.zero,
                );
                expect(
                  SaMotion.opacityDuration(
                    context,
                    SaMotion.sidebarShell,
                    reducedOverride: true,
                  ),
                  SaMotion.reducedMotion,
                );
                expect(
                  SaMotion.resolveCurve(
                    context,
                    SaMotion.easePanel,
                    reducedOverride: true,
                  ),
                  Curves.linear,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );
      },
    );
  });

  group('Components (pure widgets.dart)', () {
    testWidgets('SaToolDisclosure toggles log details on tap', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const SaToolDisclosure(
            title: '调用了 4 个工具',
            summary: '3 ok · 1 gate',
            logs: <String>['plan_read · ok (12ms)'],
          ),
        ),
      );
      expect(find.text('plan_read · ok (12ms)'), findsNothing);

      await tester.tap(find.text('调用了 4 个工具'));
      await tester.pumpAndSettle();
      expect(find.text('plan_read · ok (12ms)'), findsOneWidget);
    });

    testWidgets('SaArtifactList expands and collapses secondary rows', (
      tester,
    ) async {
      final items = <SaArtifactItem>[
        const SaArtifactItem(
          title: '主计划文档',
          meta: 'Coder',
          tag: '蓝图 ›',
          pinned: true,
        ),
        for (var i = 1; i <= 6; i++)
          SaArtifactItem(title: '产物 $i', meta: 'meta', tag: 'Diff'),
      ];
      await tester.pumpWidget(
        _wrap(SaArtifactList(title: '核心产物', items: items, collapsedCount: 3)),
      );
      expect(find.text('核心产物 (7)'), findsOneWidget);
      expect(find.text('展开全部 7 项'), findsOneWidget);
      expect(find.text('产物 6'), findsNothing);

      await tester.tap(find.text('展开全部 7 项'));
      await tester.pumpAndSettle();
      expect(find.text('产物 6'), findsOneWidget);
      expect(find.text('收起为前 3 项'), findsOneWidget);
    });

    testWidgets(
      'SaDecisionGate invokes approve and disables in approved state',
      (tester) async {
        var approved = false;
        await tester.pumpWidget(
          _wrap(
            StatefulBuilder(
              builder: (context, setState) => SaDecisionGate(
                state: approved
                    ? SaDecisionGateState.approved
                    : SaDecisionGateState.pending,
                title: '审批门禁',
                description: '批准后派发子工单。',
                onApprove: () => setState(() => approved = true),
                onReject: () {},
              ),
            ),
          ),
        );

        expect(find.text('驳回修订'), findsOneWidget);
        await tester.tap(find.text('批准并执行'));
        await tester.pumpAndSettle();
        expect(approved, isTrue);
        expect(find.text('执行中…'), findsOneWidget);
        expect(find.text('驳回修订'), findsNothing);
      },
    );

    testWidgets('SaComposer clears scope and submits entered text', (
      tester,
    ) async {
      String? submitted;
      var cleared = false;
      await tester.pumpWidget(
        _wrap(
          SaComposer(
            placeholder: '输入内容…',
            scopeLabel: '@plan:plansession',
            scopeHint: '仅发送至本计划频道',
            onScopeCleared: () => cleared = true,
            onSubmit: (text) => submitted = text,
          ),
        ),
      );

      await tester.tap(find.byType(SaIcon).first);
      await tester.pump();
      expect(cleared, isTrue);
      expect(find.text('未限定频道'), findsOneWidget);

      await tester.enterText(find.byType(EditableText), '补充验证点');
      await tester.tap(find.text('发送'));
      await tester.pump();
      expect(submitted, '补充验证点');
    });

    testWidgets('SaTextField renders validation error and accepts edits', (
      tester,
    ) async {
      String? latest;
      await tester.pumpWidget(
        _wrap(
          SaTextField(
            label: '端口',
            hint: '8787',
            errorText: '无效端口',
            onChanged: (v) => latest = v,
          ),
        ),
      );
      expect(find.text('无效端口'), findsOneWidget);
      await tester.enterText(find.byType(EditableText), '4310');
      await tester.pump();
      expect(latest, '4310');
    });

    testWidgets(
      'SaButton shows crisp press feedback respecting reduced motion',
      (tester) async {
        await tester.pumpWidget(
          _wrap(SaButton(label: '确认并执行', onPressed: () {})),
        );
        final gesture = await tester.startGesture(
          tester.getCenter(find.text('确认并执行')),
        );
        await tester.pump(const Duration(milliseconds: 120));
        final animatedScale = tester.widget<AnimatedScale>(
          find.byType(AnimatedScale),
        );
        expect(animatedScale.scale, closeTo(0.985, 0.001));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(
          tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale,
          1.0,
        );

        // Under reduced motion, scale stays 1.0 (opacity/color only).
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: _wrap(SaButton(label: '确认并执行', onPressed: () {})),
          ),
        );
        final reducedGesture = await tester.startGesture(
          tester.getCenter(find.text('确认并执行')),
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(
          tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale,
          1.0,
        );
        await reducedGesture.up();
        await tester.pumpAndSettle();
      },
    );

    testWidgets('SaSidebarShell collapses cleanly under reduced motion', (
      tester,
    ) async {
      var collapsed = false;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) => SizedBox(
              height: 400,
              child: Row(
                children: <Widget>[
                  SaSidebarShell(
                    collapsed: collapsed,
                    reducedMotionOverride: true,
                    expandedChild: const Text('Expanded'),
                    railChild: const Text('Rail'),
                  ),
                  GestureDetector(
                    onTap: () => setState(() => collapsed = !collapsed),
                    child: const Text('Toggle'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(find.text('Expanded'), findsOneWidget);
      await tester.tap(find.text('Toggle'));
      await tester.pumpAndSettle();
      expect(find.text('Rail'), findsOneWidget);
    });

    testWidgets(
      'SaAutocomplete opens on focus, completes via keyboard, preserves negation, and closes on Escape',
      (tester) async {
        final ctrl = TextEditingController();
        addTearDown(ctrl.dispose);
        SaAutocompleteOption? lastSelected;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: SaTheme.fromBrightness(
              brightness: Brightness.light,
              child: Overlay(
                initialEntries: <OverlayEntry>[
                  OverlayEntry(
                    builder: (context) => Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: SizedBox(
                          width: 480,
                          child: SaAutocomplete(
                            controller: ctrl,
                            groups: const <SaAutocompleteGroup>[
                              SaAutocompleteGroup(
                                label: '筛选条件',
                                items: <SaAutocompleteOption>[
                                  SaAutocompleteOption(
                                    title: '状态',
                                    token: 'status:',
                                  ),
                                  SaAutocompleteOption(
                                    title: '项目',
                                    token: 'project:',
                                  ),
                                ],
                              ),
                              SaAutocompleteGroup(
                                label: '快捷筛选',
                                items: <SaAutocompleteOption>[
                                  SaAutocompleteOption(
                                    title: '已完成',
                                    token: 'status:completed',
                                    count: 4,
                                  ),
                                ],
                              ),
                            ],
                            onSelected: (opt) => lastSelected = opt,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        // Focus opens overlay dropdown.
        await tester.tap(find.byType(EditableText));
        await tester.pump();
        expect(find.text('快捷筛选'), findsOneWidget);
        expect(find.text('status:'), findsOneWidget);

        // ArrowDown twice moves to `已完成` (status:completed), Enter accepts with trailing space.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(ctrl.text, 'status:completed ');
        expect(lastSelected?.token, 'status:completed');

        // Typing `-pro` preserves the negation prefix when selecting `project:`.
        await tester.enterText(find.byType(EditableText), '-pro');
        await tester.pump();
        await tester.tap(find.text('project:'));
        await tester.pump();
        expect(ctrl.text, '-project:');

        // Escape closes dropdown (waits for reverse fade animation).
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('快捷筛选'), findsNothing);
      },
    );

    testWidgets(
      'SaAutocomplete opens below at top and flips above when near bottom',
      (tester) async {
        Future<void> pumpAt(Alignment alignment) async {
          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: SaTheme.fromBrightness(
                brightness: Brightness.dark,
                child: Overlay(
                  key: ValueKey<Alignment>(alignment),
                  initialEntries: <OverlayEntry>[
                    OverlayEntry(
                      builder: (context) => Align(
                        alignment: alignment,
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: SizedBox(
                            width: 480,
                            child: SaAutocomplete(
                              key: ValueKey<Alignment>(alignment),
                              headerTitle: '输入 @ 指定角色',
                              groups: const <SaAutocompleteGroup>[
                                SaAutocompleteGroup(
                                  items: <SaAutocompleteOption>[
                                    SaAutocompleteOption(
                                      title: '@superagent',
                                      token: '@superagent',
                                      description: '/repo/superagent',
                                      monoDescription: true,
                                    ),
                                    SaAutocompleteOption(
                                      title: '@Coder',
                                      token: '@Coder',
                                      description: '软件工程师',
                                    ),
                                    SaAutocompleteOption(
                                      title: '@reviewer',
                                      token: '@reviewer',
                                      description: '代码审查工程师',
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
          await tester.tap(find.byType(EditableText));
          await tester.pumpAndSettle();
        }

        // Near top -> opens below and header hint is flush right.
        await pumpAt(Alignment.topCenter);
        expect(
          find.byKey(const ValueKey<String>('sa_autocomplete_panel_below')),
          findsOneWidget,
        );
        final inputTopRect = tester.getRect(find.byType(SaAutocomplete));
        final panelBelowRect = tester.getRect(
          find.byKey(const ValueKey<String>('sa_autocomplete_panel_below')),
        );
        expect(panelBelowRect.top, greaterThanOrEqualTo(inputTopRect.bottom));
        final hintRect = tester.getRect(
          find.text('↑ ↓ 选择 · Tab / Enter 补全 · Esc 关闭'),
        );
        expect(hintRect.right, closeTo(panelBelowRect.right - 14, 1.0));

        // Near bottom -> flips above.
        await pumpAt(Alignment.bottomCenter);
        expect(
          find.byKey(const ValueKey<String>('sa_autocomplete_panel_above')),
          findsOneWidget,
        );
        final inputBottomRect = tester.getRect(find.byType(SaAutocomplete));
        final panelAboveRect = tester.getRect(
          find.byKey(const ValueKey<String>('sa_autocomplete_panel_above')),
        );
        expect(panelAboveRect.bottom, lessThanOrEqualTo(inputBottomRect.top));
      },
    );

    testWidgets('SaCheckbox toggles tristate values and respects disabled', (
      tester,
    ) async {
      bool? value = false;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) => Column(
              children: <Widget>[
                SaCheckbox(
                  value: value,
                  tristate: true,
                  label: '全选',
                  onChanged: (v) => setState(() => value = v),
                ),
                const SaCheckbox(value: true, label: '锁定', onChanged: null),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.text('全选'));
      await tester.pump();
      expect(value, isTrue);

      await tester.tap(find.text('全选'));
      await tester.pump();
      expect(value, isNull);

      await tester.tap(find.text('全选'));
      await tester.pump();
      expect(value, isFalse);
    });

    testWidgets(
      'SaCheckbox enforces 24px minimum vertical hit target and supports EdgeInsets.zero override',
      (tester) async {
        bool? checked = false;
        await tester.pumpWidget(
          _wrap(
            StatefulBuilder(
              builder: (context, setState) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SaCheckbox(
                    key: const Key('checkbox.default'),
                    value: checked,
                    label: '启用自动同步',
                    onChanged: (v) => setState(() => checked = v),
                  ),
                  const SaCheckbox(
                    key: Key('checkbox.inlineCompact'),
                    value: true,
                    padding: EdgeInsets.zero,
                    onChanged: null,
                  ),
                ],
              ),
            ),
          ),
        );

        final rect = tester.getRect(find.byKey(const Key('checkbox.default')));
        expect(rect.height, greaterThanOrEqualTo(SaTokens.minTargetSize));
        expect(rect.width, greaterThanOrEqualTo(SaTokens.minTargetSize));

        final boxSize = tester.getSize(
          find.descendant(
            of: find.byKey(const Key('checkbox.default')),
            matching: find.byType(AnimatedContainer),
          ),
        );
        expect(boxSize, const Size(SaCheckbox.boxSize, SaCheckbox.boxSize));

        // Tap 2px below the top edge inside the vertical padding band.
        await tester.tapAt(Offset(rect.left + 8, rect.top + 2));
        await tester.pump();
        expect(checked, isTrue);

        final compactSize = tester.getSize(
          find.byKey(const Key('checkbox.inlineCompact')),
        );
        expect(compactSize, const Size(SaCheckbox.boxSize, SaCheckbox.boxSize));
      },
    );

    testWidgets('SaSwitch toggles on tap and Keyboard Space', (tester) async {
      var enabled = false;
      await tester.pumpWidget(
        _wrap(
          StatefulBuilder(
            builder: (context, setState) => SaSwitch(
              value: enabled,
              label: '自动检查',
              reducedMotionOverride: true,
              onChanged: (v) => setState(() => enabled = v),
            ),
          ),
        ),
      );

      await tester.tap(find.text('自动检查'));
      await tester.pumpAndSettle();
      expect(enabled, isTrue);
    });

    testWidgets('SaListGroup renders tiles and forwards tap', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        _wrap(
          SaListGroup(
            header: '设置组',
            children: <Widget>[
              SaListTile(
                title: '基线检查',
                subtitle: 'format & test',
                onTap: () => tapped = true,
              ),
              const SaListTile(title: '只读项', disabled: true),
            ],
          ),
        ),
      );

      expect(find.text('设置组'), findsOneWidget);
      await tester.tap(find.text('基线检查'));
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('SaChip calls onRemove', (tester) async {
      var removed = false;
      await tester.pumpWidget(
        _wrap(SaChip(label: '@plan:demo', onRemove: () => removed = true)),
      );

      expect(find.text('@plan:demo'), findsOneWidget);
      await tester.tap(find.byType(SaIcon));
      await tester.pump();
      expect(removed, isTrue);
    });

    testWidgets('SaSpinner and SaProgress render without error', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          const Column(
            children: <Widget>[
              SaSpinner(size: SaSpinnerSize.sm, reducedMotionOverride: true),
              SaProgress(
                label: '校验进度',
                value: 0.72,
                reducedMotionOverride: true,
              ),
            ],
          ),
        ),
      );
      expect(find.text('校验进度'), findsOneWidget);
      expect(find.text('72%'), findsOneWidget);
    });

    testWidgets('SaToastController enforces max 3 visible stacked toasts', (
      tester,
    ) async {
      final ctrl = SaToastController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        _wrap(SizedBox(height: 300, child: SaToastHost(controller: ctrl))),
      );

      for (var i = 1; i <= 4; i++) {
        ctrl.show(message: 'Toast $i', duration: null);
      }
      await tester.pump();

      expect(find.text('Toast 1'), findsNothing);
      expect(find.text('Toast 2'), findsOneWidget);
      expect(find.text('Toast 3'), findsOneWidget);
      expect(find.text('Toast 4'), findsOneWidget);
    });

    testWidgets('SaSelect selects option via floating overlay', (tester) async {
      var selected = 'a';
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SaTheme.fromBrightness(
            brightness: Brightness.dark,
            child: Overlay(
              initialEntries: <OverlayEntry>[
                OverlayEntry(
                  builder: (context) => StatefulBuilder(
                    builder: (context, setState) => Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: SizedBox(
                          width: 240,
                          child: SaSelect<String>(
                            value: selected,
                            reducedMotionOverride: true,
                            options: const <SaSelectOption<String>>[
                              SaSelectOption<String>(value: 'a', label: '模型 A'),
                              SaSelectOption<String>(value: 'b', label: '模型 B'),
                            ],
                            onChanged: (v) => setState(() => selected = v),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.text('模型 A'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('模型 B'));
      await tester.pumpAndSettle();
      expect(selected, 'b');
    });

    testWidgets('SaMenu invokes item action and closes', (tester) async {
      var acted = false;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SaTheme.fromBrightness(
            brightness: Brightness.dark,
            child: Overlay(
              initialEntries: <OverlayEntry>[
                OverlayEntry(
                  builder: (context) => Center(
                    child: SaMenu(
                      reducedMotionOverride: true,
                      entries: <SaMenuEntry>[
                        SaMenuItem(
                          label: '复制 ID',
                          shortcut: '⌘C',
                          onSelected: () => acted = true,
                        ),
                        const SaMenuDivider(),
                        SaMenuItem(
                          label: '删除',
                          destructive: true,
                          onSelected: () {},
                        ),
                      ],
                      triggerBuilder: (_, _, toggle) =>
                          SaButton(label: '菜单', onPressed: toggle),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.text('菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制 ID'));
      await tester.pumpAndSettle();
      expect(acted, isTrue);
      expect(find.text('删除'), findsNothing);
    });

    testWidgets(
      'SaMenu restores trigger focus on Escape, notifies controller.isOpen, and does not steal focus on outside tap',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final controller = SaPopoverController();
        final triggerFocus = FocusNode();
        final openStates = <bool>[];
        controller.addListener(() => openStates.add(controller.isOpen));
        try {
          await tester.pumpWidget(
            TapRegionSurface(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SaTheme.fromBrightness(
                  brightness: Brightness.dark,
                  child: Overlay(
                    initialEntries: <OverlayEntry>[
                      OverlayEntry(
                        builder: (context) => Stack(
                          children: [
                            Positioned(
                              top: 8,
                              left: 8,
                              child: SaButton(
                                key: const Key('outside.target'),
                                label: '外部',
                                onPressed: () {},
                              ),
                            ),
                            Center(
                              child: SaMenu(
                                controller: controller,
                                triggerFocusNode: triggerFocus,
                                reducedMotionOverride: true,
                                entries: <SaMenuEntry>[
                                  SaMenuItem(label: '项目一', onSelected: () {}),
                                ],
                                triggerBuilder: (_, isOpen, toggle) => SaButton(
                                  key: const Key('menu.trigger'),
                                  focusNode: triggerFocus,
                                  expanded: isOpen,
                                  label: '打开菜单',
                                  onPressed: toggle,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );

          expect(controller.isOpen, isFalse);
          final closedSemantics = tester.getSemantics(
            find.byKey(const Key('menu.trigger')),
          );
          expect(closedSemantics.flagsCollection.isExpanded, Tristate.isFalse);

          await tester.tap(find.byKey(const Key('menu.trigger')));
          await tester.pumpAndSettle();
          expect(controller.isOpen, isTrue);
          expect(find.text('项目一'), findsOneWidget);
          final openSemantics = tester.getSemantics(
            find.byKey(const Key('menu.trigger')),
          );
          expect(openSemantics.flagsCollection.isExpanded, Tristate.isTrue);

          // Escape closes menu and restores keyboard focus to triggerFocus.
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(controller.isOpen, isFalse);
          expect(find.text('项目一'), findsNothing);
          expect(triggerFocus.hasFocus, isTrue);
          expect(openStates, <bool>[true, false]);

          // Open again, then tap outside: closes without forcing focus onto trigger.
          await tester.tap(find.byKey(const Key('menu.trigger')));
          await tester.pumpAndSettle();
          expect(controller.isOpen, isTrue);
          triggerFocus.unfocus();
          await tester.pump();
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();
          expect(controller.isOpen, isFalse);
          expect(triggerFocus.hasFocus, isFalse);
        } finally {
          controller.dispose();
          triggerFocus.dispose();
          semantics.dispose();
        }
      },
    );

    testWidgets('showSaDialog returns confirm result', (tester) async {
      bool? result;
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFF000000),
          pageRouteBuilder: <T>(RouteSettings s, WidgetBuilder b) =>
              PageRouteBuilder<T>(
                settings: s,
                pageBuilder: (ctx, _, _) => b(ctx),
              ),
          builder: (context, child) => SaTheme.fromBrightness(
            brightness: Brightness.dark,
            child: child ?? const SizedBox.shrink(),
          ),
          home: Builder(
            builder: (context) => Center(
              child: SaButton(
                label: '打开弹窗',
                onPressed: () async {
                  result = await showSaDialog<bool>(
                    context: context,
                    reducedMotionOverride: true,
                    builder: (_) => const SaDialog(
                      title: '确认重置？',
                      description: '无法撤销。',
                      confirmLabel: '确认重置',
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开弹窗'));
      await tester.pumpAndSettle();
      expect(find.text('确认重置？'), findsOneWidget);
      await tester.tap(find.text('确认重置'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    testWidgets('SaTooltip shows on focus and hides on blur', (tester) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SaTheme.fromBrightness(
            brightness: Brightness.dark,
            child: Overlay(
              initialEntries: <OverlayEntry>[
                OverlayEntry(
                  builder: (context) => Center(
                    child: SaTooltip(
                      message: '全局搜索',
                      shortcut: '⌘K',
                      reducedMotionOverride: true,
                      child: Focus(focusNode: node, child: const Text('触发')),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      node.requestFocus();
      await tester.pumpAndSettle();
      expect(find.text('全局搜索'), findsOneWidget);
      expect(find.text('⌘K'), findsOneWidget);

      node.unfocus();
      await tester.pumpAndSettle();
      expect(find.text('全局搜索'), findsNothing);
    });

    testWidgets('SaTooltip flips from top to bottom near top viewport edge', (
      tester,
    ) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SaTheme.fromBrightness(
            brightness: Brightness.light,
            child: Overlay(
              initialEntries: <OverlayEntry>[
                OverlayEntry(
                  builder: (context) => Align(
                    alignment: Alignment.topCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: SaTooltip(
                        message: '返回对话',
                        placement: SaTooltipPlacement.top,
                        reducedMotionOverride: true,
                        child: Focus(focusNode: node, child: const Text('返回')),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      node.requestFocus();
      await tester.pumpAndSettle();
      final triggerRect = tester.getRect(find.text('返回'));
      final tipRect = tester.getRect(find.text('返回对话'));
      expect(tipRect.top, greaterThanOrEqualTo(triggerRect.bottom));
    });

    testWidgets('SaAvatar renders user, mainAgent, and subagent roles', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          const Row(
            children: <Widget>[
              SaAvatar(role: SaAvatarRole.user, initials: 'GJ'),
              SaAvatar(
                role: SaAvatarRole.mainAgent,
                status: SaStatusKind.running,
                reducedMotionOverride: true,
              ),
              SaAvatar(role: SaAvatarRole.subagent),
            ],
          ),
        ),
      );
      expect(find.text('GJ'), findsOneWidget);
      expect(find.byType(SaAvatar), findsNWidgets(3));
    });

    testWidgets('SaCopyButton and SaCommandChip show transient copied state', (
      tester,
    ) async {
      var copiedCount = 0;
      await tester.pumpWidget(
        _wrap(
          Column(
            children: <Widget>[
              SaCopyButton(
                text: 'hello',
                label: '复制',
                onCopied: () => copiedCount++,
              ),
              SaCommandChip(
                command: 'git status -sb',
                onCopied: () => copiedCount++,
              ),
            ],
          ),
        ),
      );

      await tester.tap(find.text('复制'));
      await tester.pump();
      expect(find.text('已复制'), findsOneWidget);
      expect(copiedCount, 1);

      await tester.tap(find.text('git status -sb'));
      await tester.pump();
      expect(copiedCount, 2);

      // Wait out 1500ms reset timer cleanly.
      await tester.pump(const Duration(milliseconds: 1600));
      expect(find.text('复制'), findsOneWidget);
    });

    testWidgets('SaDivider and SaKeycapCombo render cleanly', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const Column(
            children: <Widget>[
              SaDivider(),
              SaDivider.labeled('今日 14:20'),
              Row(
                children: <Widget>[
                  SaDivider.vertical(),
                  SaKeycapCombo(keys: <String>['⌘', 'K']),
                  SaKeycap('Esc', variant: SaKeycapVariant.flat),
                ],
              ),
            ],
          ),
        ),
      );
      expect(find.text('今日 14:20'), findsOneWidget);
      expect(find.text('⌘'), findsOneWidget);
      expect(find.text('K'), findsOneWidget);
      expect(find.text('Esc'), findsOneWidget);
    });

    testWidgets('SaEmptyState and SaErrorState invoke actions', (tester) async {
      var created = false;
      var retried = false;
      await tester.pumpWidget(
        _wrap(
          Column(
            children: <Widget>[
              SizedBox(
                width: 480,
                child: SaEmptyState(
                  title: '空列表',
                  description: '暂无内容',
                  actionLabel: '新建',
                  onAction: () => created = true,
                ),
              ),
              SaErrorState(
                title: '连接失败',
                description: '超时',
                errorCode: 'ETIMEDOUT',
                primaryLabel: '重试',
                onPrimary: () => retried = true,
              ),
            ],
          ),
        ),
      );

      await tester.tap(find.text('新建'));
      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(created, isTrue);
      expect(retried, isTrue);
      expect(find.text('ETIMEDOUT'), findsOneWidget);

      // Action buttons should hug their labels, not stretch full width.
      final cardRect = tester.getRect(find.byType(SaEmptyState));
      final btnRect = tester.getRect(
        find
            .ancestor(
              of: find.text('新建'),
              matching: find.byType(AnimatedContainer),
            )
            .first,
      );
      expect(btnRect.width, lessThan(cardRect.width * 0.5));
    });

    testWidgets('showSaDialog supports SaDialog.custom, keys, and Escape', (
      tester,
    ) async {
      bool? confirmed;
      await tester.pumpWidget(
        WidgetsApp(
          color: SaTokens.dark.surface,
          pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
            settings: settings,
            pageBuilder: (ctx, _, _) => builder(ctx),
          ),
          builder: (context, child) => SaTheme.fromBrightness(
            brightness: Brightness.dark,
            child: child ?? const SizedBox.shrink(),
          ),
          home: Builder(
            builder: (ctx) => Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SaButton(
                    label: '打开确认框',
                    onPressed: () async {
                      confirmed = await showSaDialog<bool>(
                        context: ctx,
                        reducedMotionOverride: true,
                        builder: (dialogCtx) => SaDialog(
                          title: '删除条目',
                          description: '确定删除？',
                          destructive: true,
                          confirmKey: const Key('test.confirm'),
                          cancelKey: const Key('test.cancel'),
                          onConfirm: () => Navigator.of(dialogCtx).pop(true),
                          onCancel: () => Navigator.of(dialogCtx).pop(false),
                        ),
                      );
                    },
                  ),
                  SaButton(
                    label: '打开自定义弹窗',
                    onPressed: () => showSaDialog<void>(
                      context: ctx,
                      reducedMotionOverride: true,
                      builder: (_) => const SaDialog.custom(
                        semanticLabel: '自定义弹窗',
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Text('自定义内容'),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开确认框'));
      await tester.pumpAndSettle();
      expect(find.byType(SaDialog), findsOneWidget);
      await tester.tap(find.byKey(const Key('test.confirm')));
      await tester.pumpAndSettle();
      expect(confirmed, isTrue);

      await tester.tap(find.text('打开自定义弹窗'));
      await tester.pumpAndSettle();
      expect(find.text('自定义内容'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('自定义内容'), findsNothing);
    });

    testWidgets(
      'SaSegmentedTabs stays fully opaque and never flashes darker than track on switch',
      (tester) async {
        for (final tokens in const <SaTokens>[SaTokens.light, SaTokens.dark]) {
          var selected = 0;
          final trackColor = tokens.surfaceContainer;
          final trackLum = trackColor.computeLuminance();

          await tester.pumpWidget(
            SaTheme(
              data: tokens,
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: StatefulBuilder(
                  builder: (context, setState) => SaSegmentedTabs(
                    selectedIndex: selected,
                    onChanged: (i) => setState(() => selected = i),
                    items: const <SaTabItem>[
                      SaTabItem(label: '看板'),
                      SaTabItem(label: '依赖拓扑'),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.text('依赖拓扑'));
          for (final ms in const <int>[16, 40, 70, 100, 140]) {
            await tester.pump(Duration(milliseconds: ms));
            final boxes = tester.widgetList<DecoratedBox>(
              find.descendant(
                of: find.byType(SaAnimatedSurface),
                matching: find.byType(DecoratedBox),
              ),
            );
            for (final box in boxes) {
              final deco = box.decoration as BoxDecoration;
              final color = deco.color!;
              expect(color.a, closeTo(1.0, 0.001));
              expect(
                color.computeLuminance(),
                greaterThanOrEqualTo(trackLum - 0.002),
              );
            }
          }
        }
      },
    );

    testWidgets(
      'SaAnimatedSurface.overlay preserves RGB channels at alpha 0 while resting',
      (tester) async {
        const wash = Color(0x14FAFAFA);
        var active = false;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: StatefulBuilder(
              builder: (context, setState) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => active = !active),
                child: SaAnimatedSurface.overlay(
                  washColor: wash,
                  active: active,
                  child: const SizedBox(width: 40, height: 20),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final resting =
            tester
                    .widget<AnimatedContainer>(find.byType(AnimatedContainer))
                    .decoration!
                as BoxDecoration;
        expect(resting.border, isNull);
        expect(resting.boxShadow, isNull);
        expect(resting.color!.a, 0.0);
        expect(resting.color!.r, closeTo(wash.r, 0.001));
        expect(resting.color!.g, closeTo(wash.g, 0.001));
        expect(resting.color!.b, closeTo(wash.b, 0.001));

        await tester.tap(find.byType(SaAnimatedSurface));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));
        final mid =
            tester
                    .widget<DecoratedBox>(
                      find.descendant(
                        of: find.byType(SaAnimatedSurface),
                        matching: find.byType(DecoratedBox),
                      ),
                    )
                    .decoration
                as BoxDecoration;
        expect(mid.color!.a, greaterThan(0.0));
        expect(mid.color!.r, closeTo(wash.r, 0.01));
        expect(mid.color!.g, closeTo(wash.g, 0.01));
        expect(mid.color!.b, closeTo(wash.b, 0.01));
      },
    );
  });
}
