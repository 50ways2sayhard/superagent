import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/composer_reply_target.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/core/widgets/status_indicators.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/active_plans_composer_strip.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/ui/center/composer_routing_bar.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_ui/superagent_ui.dart';

Widget _wrapApp(Widget child, {Brightness brightness = Brightness.light}) {
  final isDark = brightness == Brightness.dark;
  final fTheme = isDark
      ? systemCjkDarkDesktopTheme
      : systemCjkLightDesktopTheme;
  final tokens = isDark ? AppVisualTokens.dark : AppVisualTokens.light;
  return MaterialApp(
    theme: (isDark ? ThemeData.dark() : ThemeData.light()).copyWith(
      extensions: [tokens],
    ),
    home: SaTheme(
      data: isDark ? SaTokens.dark : SaTokens.light,
      child: AppTheme(
        data: fTheme,
        child: Scaffold(
          backgroundColor: tokens.canvas,
          body: Align(alignment: Alignment.bottomCenter, child: child),
        ),
      ),
    ),
  );
}

List<PlanDetailView> _samplePlans() => const [
  PlanDetailView(
    id: 1,
    slug: 'mobile-composer-layout-optimization',
    title: '优化移动端消息输入与计划栏布局防止窄屏溢出',
    status: PlanStatus.pendingAcceptance,
    stepCount: 3,
    expandedStepCount: 3,
    completedTaskCount: 3,
    totalTaskCount: 3,
    updatedAt: 4000,
  ),
  PlanDetailView(
    id: 2,
    slug: 'routing-prediction-refactor',
    title: '重构路由分派预测与角色选择弹窗截断逻辑',
    status: PlanStatus.pendingReview,
    stepCount: 5,
    expandedStepCount: 0,
    completedTaskCount: 0,
    totalTaskCount: 0,
    updatedAt: 3000,
  ),
  PlanDetailView(
    id: 3,
    slug: 'backlog-startup-flow',
    title: '批量启动待执行工单任务队列并同步状态',
    status: PlanStatus.executing,
    stepCount: 2,
    expandedStepCount: 2,
    completedTaskCount: 1,
    totalTaskCount: 3,
    backlogTaskCount: 2,
    updatedAt: 2000,
  ),
  PlanDetailView(
    id: 4,
    slug: 'fourth-overflow-plan',
    title: '第四个活跃计划用于触发查看全部入口',
    status: PlanStatus.drafting,
    stepCount: 1,
    expandedStepCount: 0,
    updatedAt: 1000,
  ),
];

void main() {
  group('Narrow-pane ActivePlansComposerStrip horizontal pill strip', () {
    testWidgets(
      'at 390px renders horizontal scrollable pill strip with StatusDot and zero overflow',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final plans = _samplePlans();
        await tester.pumpWidget(
          _wrapApp(
            ActivePlansComposerStrip(
              plans: PlansState(
                plans: plans,
                pendingHumanQuestionCounts: const {1: 1},
              ),
              onCitePlan: (_) {},
              onOpenPlan: (_) {},
              onOpenAllPlans: () {},
              onAcceptPlan: (_) {},
              onExecutePlan: (_) {},
              onStartBacklog: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const Key('shell.composer.activePlans')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.activePlans.toggle')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.composer.activePlans.popover')),
          findsNothing,
        );
        expect(find.byType(StatusDot), findsNWidgets(3));
        expect(
          find.byKey(
            const Key(
              'shell.composer.activePlan.mobile-composer-layout-optimization',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('shell.composer.activePlan.routing-prediction-refactor'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('shell.composer.activePlan.backlog-startup-flow'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('shell.composer.activePlan.fourth-overflow-plan'),
          ),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.composer.activePlans.more')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'tapping accept, execute, startBacklog, cite, card, and more invokes callbacks',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final accepted = <int>[];
        final executed = <int>[];
        final started = <int>[];
        final cited = <String>[];
        final opened = <int>[];
        var openedAll = 0;

        await tester.pumpWidget(
          _wrapApp(
            ActivePlansComposerStrip(
              plans: PlansState(plans: _samplePlans()),
              onCitePlan: cited.add,
              onOpenPlan: opened.add,
              onOpenAllPlans: () => openedAll++,
              onAcceptPlan: accepted.add,
              onExecutePlan: executed.add,
              onStartBacklog: started.add,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scroll = find.descendant(
          of: find.byKey(const Key('shell.composer.activePlans')),
          matching: find.byType(Scrollable),
        );

        Future<void> tapChipControl(Key key) async {
          final finder = find.byKey(key);
          await tester.scrollUntilVisible(finder, 120, scrollable: scroll);
          await tester.pumpAndSettle();
          await tester.tap(finder);
          await tester.pumpAndSettle();
        }

        await tapChipControl(
          const Key(
            'shell.composer.activePlan.accept.mobile-composer-layout-optimization',
          ),
        );
        expect(accepted, [1]);

        await tapChipControl(
          const Key(
            'shell.composer.activePlan.execute.routing-prediction-refactor',
          ),
        );
        expect(executed, [2]);

        await tapChipControl(
          const Key(
            'shell.composer.activePlan.startBacklog.backlog-startup-flow',
          ),
        );
        expect(started, [3]);

        await tapChipControl(
          const Key(
            'shell.composer.activePlan.cite.routing-prediction-refactor',
          ),
        );
        expect(cited, ['routing-prediction-refactor']);

        await tester.scrollUntilVisible(
          find.byKey(
            const Key(
              'shell.composer.activePlan.mobile-composer-layout-optimization',
            ),
          ),
          -120,
          scrollable: scroll,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const Key(
              'shell.composer.activePlan.mobile-composer-layout-optimization',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(opened, [1]);

        await tapChipControl(const Key('shell.composer.activePlans.more'));
        expect(openedAll, 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'pendingQuestions > 0 with long action label and large text scale does not overflow on ultra-narrow width',
      (tester) async {
        tester.view.physicalSize = const Size(240, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const plan = PlanDetailView(
          id: 9,
          slug: 'pending-q-long-action',
          title: '超窄屏和大字号下验证待你回答徽章与执行剩余步骤不溢出',
          status: PlanStatus.executing,
          stepCount: 5,
          expandedStepCount: 2,
          completedTaskCount: 1,
          totalTaskCount: 4,
          updatedAt: 5000,
        );

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(240, 844),
              textScaler: TextScaler.linear(1.5),
            ),
            child: _wrapApp(
              ActivePlansComposerStrip(
                plans: const PlansState(
                  plans: [plan],
                  pendingHumanQuestionCounts: {9: 2},
                ),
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
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(
            const Key(
              'shell.composer.activePlan.pendingQuestion.pending-q-long-action',
            ),
          ),
          findsOneWidget,
        );
        expect(find.text('执行剩余步骤'), findsOneWidget);
      },
    );

    testWidgets('preserves inline expanded strip at 480px and above', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(640, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _wrapApp(
          SizedBox(
            width: 520,
            child: ActivePlansComposerStrip(
              plans: PlansState(plans: _samplePlans()),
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

      expect(tester.takeException(), isNull);
      // Inline expanded rows are immediately visible without opening a popover.
      expect(
        find.byKey(const Key('shell.composer.activePlans.popover')),
        findsNothing,
      );
      expect(
        find.byKey(
          const Key(
            'shell.composer.activePlan.mobile-composer-layout-optimization',
          ),
        ),
        findsOneWidget,
      );
    });
  });

  group('Narrow-pane composer truncation, send button gating, and theming', () {
    testWidgets(
      'at 390px truncates 40-char reply plan slug, long destination bar, and long routing role with zero overflow',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const longSlug = 'very-long-plan-slug-forty-characters-012';
        expect(longSlug.length, 40);
        const longRoleName = 'super-long-architect-specialist-role-name-v2';

        final controller = WorkbenchComposerController();
        addTearDown(controller.dispose);
        controller.selectReplyTarget(
          const ComposerReplyTarget(
            planId: 1,
            author: 'Architect',
            preview: '请确认移动端 390px 布局以及计划回复头部截断不会触发水平溢出',
            planSlug: longSlug,
            defaultFork: false,
            isFork: false,
          ),
        );
        controller.textController.text = '@$longRoleName ';

        await tester.pumpWidget(
          _wrapApp(
            WorkbenchComposer(
              controller: controller,
              conn: const HubConnectionState(
                hubUrl: 'http://127.0.0.1:7777',
                phase: HubConnectionPhase.connected,
              ),
              gov: const GovernanceState(
                roles: [
                  RoleView(
                    name: longRoleName,
                    prompt: 'Role',
                    providerName: 'openai',
                    providerKind: 'approved_saas',
                    modelId: 'gpt-5.5',
                    workers: ['w1'],
                    collaboration: 'solo',
                  ),
                ],
                projects: [
                  ProjectView(
                    name: 'superagent',
                    kind: 'local',
                    path: '/tmp/superagent',
                  ),
                ],
              ),
              board: const TicketBoardState(),
              detail: const TicketDetailState(),
              session: const MainSessionState(),
              destinationBadge: 'plan:very-long-destination-badge-identifier',
              destinationMeta: 'superagent-mobile-workspace',
              destinationNote: '仅发送至本计划频道，不会触发其他工单路由分派流程',
              onJumpToMessage: (_) {},
              onMessageSent: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);

        // 1. Reply header badge is constrained <= 180px and uses ellipsis.
        final replyBadgeFinder = find.byKey(
          const Key('shell.composerReplyPlanBadge'),
        );
        expect(replyBadgeFinder, findsOneWidget);
        expect(
          tester.getSize(replyBadgeFinder).width,
          lessThanOrEqualTo(180.0),
        );
        final replyBadgeText = tester.widget<Text>(
          find.descendant(of: replyBadgeFinder, matching: find.byType(Text)),
        );
        expect(replyBadgeText.overflow, TextOverflow.ellipsis);

        // Reply bar has no 13px top radius (relies on outer ClipRRect).
        final replyBar = tester.widget<SaAnimatedSurface>(
          find.byKey(const Key('shell.composerReplyBar')),
        );
        expect(replyBar.borderRadius, isNull);
        expect(replyBar.color, AppVisualTokens.light.subtleTint);

        // 2. Destination bar renders with ellipsis truncation and zero overflow.
        final destBarFinder = find.byKey(
          const Key('shell.composerDestinationBar'),
        );
        expect(destBarFinder, findsOneWidget);
        final destNoteText = tester.widget<Text>(
          find.text('仅发送至本计划频道，不会触发其他工单路由分派流程'),
        );
        expect(destNoteText.overflow, TextOverflow.ellipsis);

        // 3. Route trigger pill is constrained <= 160px and uses ellipsis.
        final routeTriggerFinder = find.byKey(
          const Key('shell.composer.routeTrigger'),
        );
        expect(routeTriggerFinder, findsOneWidget);
        expect(
          tester.getSize(routeTriggerFinder).width,
          lessThanOrEqualTo(160.0),
        );
        final routeRoleText = tester.widget<Text>(
          find.descendant(
            of: routeTriggerFinder,
            matching: find.text(longRoleName),
          ),
        );
        expect(routeRoleText.overflow, TextOverflow.ellipsis);
      },
    );

    testWidgets(
      'ComposerRoutingBar ticket mode truncates long responderHint <= 160px with zero overflow',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const longRole = 'extremely-long-ticket-responder-role-name';
        await tester.pumpWidget(
          _wrapApp(
            const ComposerRoutingBar(
              isTicketMode: true,
              openTicket: TicketSummary(
                id: 'T-1',
                shortName: 't-1',
                role: longRole,
                phase: TicketPhase.working,
              ),
              draftText: '',
              roles: [
                RoleView(
                  name: longRole,
                  prompt: 'Role',
                  providerName: 'openai',
                  providerKind: 'approved_saas',
                  modelId: 'gpt-5.5',
                  workers: ['w1'],
                  collaboration: 'solo',
                ),
              ],
              projects: [],
              onSelectRole: _noopRole,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final routingBarFinder = find.byKey(
          const Key('shell.composer.routingBar'),
        );
        expect(
          tester.getSize(routingBarFinder).width,
          lessThanOrEqualTo(160.0),
        );
        final hintText = tester.widget<Text>(
          find.byKey(const Key('shell.composer.responderHint')),
        );
        expect(hintText.overflow, TextOverflow.ellipsis);
      },
    );

    testWidgets(
      'shell.composerSendButton blocks empty clicks and paints actionBgHover when hovered while enabled',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var submitCalls = 0;
        final controller = WorkbenchComposerController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          _wrapApp(
            WorkbenchComposer(
              controller: controller,
              conn: const HubConnectionState(
                hubUrl: 'http://127.0.0.1:7777',
                phase: HubConnectionPhase.connected,
              ),
              gov: const GovernanceState(),
              board: const TicketBoardState(),
              detail: const TicketDetailState(),
              session: const MainSessionState(),
              onJumpToMessage: (_) {},
              onMessageSent: () {},
              onSubmitOverride:
                  ({
                    required text,
                    draftText,
                    required images,
                    required replyTarget,
                  }) {
                    submitCalls++;
                    return true;
                  },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final sendFinder = find.byKey(const Key('shell.composerSendButton'));
        final emptyBtn = tester.widget<AppIconButton>(sendFinder);
        expect(emptyBtn.onPress, isNull);
        expect(
          emptyBtn.hoverBackgroundColor,
          AppVisualTokens.light.actionDisabledBg,
        );

        // Tapping empty send button must not invoke submit.
        await tester.tap(sendFinder);
        await tester.pumpAndSettle();
        expect(submitCalls, 0);

        // Typing text enables send button and configures actionBgHover.
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'hello',
        );
        await tester.pumpAndSettle();

        final enabledBtn = tester.widget<AppIconButton>(sendFinder);
        expect(enabledBtn.onPress, isNotNull);
        expect(
          enabledBtn.hoverBackgroundColor,
          AppVisualTokens.light.actionBgHover,
        );

        // Hovering enabled send button paints tokens.actionBgHover.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: tester.getCenter(sendFinder));
        await tester.pumpAndSettle();

        final sendContainer = tester.widget<AnimatedContainer>(
          find.descendant(
            of: sendFinder,
            matching: find.byType(AnimatedContainer),
          ),
        );
        expect(
          (sendContainer.decoration! as BoxDecoration).color,
          AppVisualTokens.light.actionBgHover,
        );

        // Clearing text and staging an image keeps send button enabled.
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          '',
        );
        controller.addStagedImages([
          ImageAttachmentView.fromBytes(
            Uint8List.fromList([137, 80, 78, 71]),
            'image/png',
          ),
        ]);
        await tester.pumpAndSettle();
        expect(tester.widget<AppIconButton>(sendFinder).onPress, isNotNull);
      },
    );

    testWidgets(
      'light and dark themes style pill strip and reply header with design tokens',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        for (final brightness in [Brightness.light, Brightness.dark]) {
          final tokens = brightness == Brightness.dark
              ? AppVisualTokens.dark
              : AppVisualTokens.light;
          final expectedSa = brightness == Brightness.dark
              ? SaTokens.dark
              : SaTokens.light;
          final controller = WorkbenchComposerController();
          controller.selectReplyTarget(
            const ComposerReplyTarget(
              jumpTargetId: 'msg-42',
              planId: 1,
              author: 'Architect',
              preview: 'Theme verification preview',
              planSlug: 'theme-check-plan',
              defaultFork: false,
              isFork: false,
            ),
          );

          await tester.pumpWidget(
            KeyedSubtree(
              key: ValueKey(brightness),
              child: _wrapApp(
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ActivePlansComposerStrip(
                      plans: PlansState(plans: _samplePlans()),
                      onCitePlan: (_) {},
                      onOpenPlan: (_) {},
                      onOpenAllPlans: () {},
                      onAcceptPlan: (_) {},
                      onExecutePlan: (_) {},
                      onStartBacklog: (_) {},
                    ),
                    WorkbenchComposer(
                      controller: controller,
                      conn: const HubConnectionState(
                        hubUrl: 'http://127.0.0.1:7777',
                        phase: HubConnectionPhase.connected,
                      ),
                      gov: const GovernanceState(),
                      board: const TicketBoardState(),
                      detail: const TicketDetailState(),
                      session: const MainSessionState(),
                      onJumpToMessage: (_) {},
                      onMessageSent: () {},
                    ),
                  ],
                ),
                brightness: brightness,
              ),
            ),
          );
          await tester.pumpAndSettle();

          final firstChip = find.byKey(
            const Key(
              'shell.composer.activePlan.mobile-composer-layout-optimization',
            ),
          );
          final chipMaterial = tester.widget<Material>(
            find.ancestor(of: firstChip, matching: find.byType(Material)).first,
          );
          expect(chipMaterial.color, expectedSa.surfaceContainerLow);

          // Reply header uses tokens.subtleTint (tokens.hover on hover) and plan badge uses tokens.elevated.
          final replyBarFinder = find.byKey(
            const Key('shell.composerReplyBar'),
          );
          final replyBar = tester.widget<SaAnimatedSurface>(replyBarFinder);
          expect(replyBar.color, tokens.subtleTint);
          final replyBadge = tester.widget<Container>(
            find.byKey(const Key('shell.composerReplyPlanBadge')),
          );
          final replyBadgeDeco = replyBadge.decoration! as BoxDecoration;
          expect(replyBadgeDeco.color, tokens.subtleTint);
          expect(replyBadgeDeco.color, isNot(tokens.elevated));

          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(
            location: tester.getTopLeft(replyBarFinder) + const Offset(24, 14),
          );
          await tester.pumpAndSettle();
          final hoveredReplyBar = tester.widget<SaAnimatedSurface>(
            replyBarFinder,
          );
          expect(hoveredReplyBar.color, tokens.hover);

          await mouse.removePointer();
          expect(tester.takeException(), isNull);

          controller.dispose();
        }
      },
    );
  });
}

void _noopRole(String? _) {}
