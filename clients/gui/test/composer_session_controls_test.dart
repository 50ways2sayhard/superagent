import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/composer_reply_target.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/shared/thinking_level_options.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/shell/ui/center/composer_session_controls.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

Widget _wrapTestApp(Widget child) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(width: 720, child: child),
        ),
      ),
    ),
  );
}

void main() {
  const claudeProfile = FleetProfileView(
    id: 'claude-dev',
    agent: 'claude_code',
    providerKind: 'approved_saas',
    providerName: 'anthropic',
    permissionMode: 'acceptEdits',
    effort: 'medium',
  );

  const codexProfile = FleetProfileView(
    id: 'codex-dev',
    agent: 'codex',
    providerKind: 'approved_saas',
    providerName: 'openai',
    sandboxPolicy: 'workspace-write',
    effort: 'medium',
  );

  const piProfile = FleetProfileView(
    id: 'pi-dev',
    agent: 'pi',
    providerKind: 'approved_saas',
    providerName: 'anthropic',
  );

  const devRole = RoleView(
    name: 'dev',
    prompt: 'Implement changes',
    providerName: 'anthropic',
    providerKind: 'approved_saas',
    modelId: 'claude-sonnet-4-6',
    workers: ['claude-dev'],
    collaboration: 'solo',
  );

  const codexRole = RoleView(
    name: 'codex-dev',
    prompt: 'Implement changes',
    providerName: 'openai',
    providerKind: 'approved_saas',
    modelId: 'gpt-5',
    workers: ['codex-dev'],
    collaboration: 'solo',
  );

  const reviewerRole = RoleView(
    name: 'reviewer',
    prompt: 'Review changes',
    providerName: 'anthropic',
    providerKind: 'approved_saas',
    modelId: 'claude-sonnet-4-6',
    workers: ['claude-dev'],
    collaboration: 'solo',
  );

  group('resolveSessionControls & payload mapping', () {
    test('enforces Claude profile ceiling and populates effort levels from ModelCatalog metadata', () {
      const catalog = ModelCatalogView(
        providers: [
          ModelCatalogProviderView(
            id: 'anthropic',
            models: [
              ModelCatalogEntryView(
                id: 'claude-sonnet-4-6',
                effortLevels: ['low', 'medium', 'high', 'max'],
              ),
            ],
          ),
        ],
      );
      final resolved = resolveSessionControls(
        profiles: const [claudeProfile],
        roles: const [devRole],
        projects: const [],
        defaultRole: 'dev',
        draftText: '',
        modelCatalog: catalog,
        isAdmin: true,
      );

      expect(resolved.primaryAgent, 'claude_code');
      expect(resolved.allowedEfforts, const ['low', 'medium', 'high', 'max']);

      final byOpt = {for (final c in resolved.permissionChoices) c.option: c};
      expect(byOpt[SessionPermissionOption.profileDefault]!.locked, isFalse);
      expect(byOpt[SessionPermissionOption.plan]!.locked, isFalse);
      expect(byOpt[SessionPermissionOption.defaultMode]!.locked, isFalse);
      expect(byOpt[SessionPermissionOption.acceptEdits]!.locked, isFalse);
      expect(byOpt[SessionPermissionOption.auto]!.locked, isTrue);
      expect(byOpt[SessionPermissionOption.fullAccess]!.locked, isTrue);
      expect(
        byOpt[SessionPermissionOption.fullAccess]!.lockedReason,
        contains('上限'),
      );

      // Cycling skips locked options.
      var opt = SessionPermissionOption.profileDefault;
      opt = cycleSessionPermissionOption(opt, resolved);
      expect(opt, SessionPermissionOption.plan);
      opt = cycleSessionPermissionOption(opt, resolved);
      expect(opt, SessionPermissionOption.defaultMode);
      opt = cycleSessionPermissionOption(opt, resolved);
      expect(opt, SessionPermissionOption.acceptEdits);
      opt = cycleSessionPermissionOption(opt, resolved);
      expect(opt, SessionPermissionOption.profileDefault);

      // Absent catalog metadata falls back conservatively to kAllThinkingLevels.
      final withoutCatalog = resolveSessionControls(
        profiles: const [claudeProfile],
        roles: const [devRole],
        projects: const [],
        defaultRole: 'dev',
        draftText: '',
      );
      expect(withoutCatalog.allowedEfforts, kAllThinkingLevels);
    });

    test(
      'unconfigured profiles fail closed and non-admins have fullAccess locked',
      () {
        const unconfiguredClaude = FleetProfileView(
          id: 'claude-unset',
          agent: 'claude_code',
          providerKind: 'approved_saas',
          providerName: 'anthropic',
        );
        final failClosed = resolveSessionControls(
          profiles: const [unconfiguredClaude],
          roles: const [],
          projects: const [],
          draftText: '',
        );
        final fcByOpt = {
          for (final c in failClosed.permissionChoices) c.option: c,
        };
        expect(fcByOpt[SessionPermissionOption.plan]!.locked, isFalse);
        expect(fcByOpt[SessionPermissionOption.defaultMode]!.locked, isFalse);
        expect(fcByOpt[SessionPermissionOption.acceptEdits]!.locked, isTrue);
        expect(fcByOpt[SessionPermissionOption.auto]!.locked, isTrue);
        expect(fcByOpt[SessionPermissionOption.fullAccess]!.locked, isTrue);

        const fullClaude = FleetProfileView(
          id: 'claude-full',
          agent: 'claude_code',
          providerKind: 'approved_saas',
          providerName: 'anthropic',
          permissionMode: 'bypassPermissions',
        );
        final nonAdminResolved = resolveSessionControls(
          profiles: const [fullClaude],
          roles: const [],
          projects: const [],
          draftText: '',
        );
        final naByOpt = {
          for (final c in nonAdminResolved.permissionChoices) c.option: c,
        };
        expect(naByOpt[SessionPermissionOption.auto]!.locked, isFalse);
        expect(naByOpt[SessionPermissionOption.fullAccess]!.locked, isTrue);
        expect(
          naByOpt[SessionPermissionOption.fullAccess]!.lockedReason,
          contains('管理员'),
        );

        final adminResolved = resolveSessionControls(
          profiles: const [fullClaude],
          roles: const [],
          projects: const [],
          draftText: '',
          isAdmin: true,
        );
        final adminByOpt = {
          for (final c in adminResolved.permissionChoices) c.option: c,
        };
        expect(adminByOpt[SessionPermissionOption.fullAccess]!.locked, isFalse);
      },
    );

    test('distinguishes explicit default permissionMode from profileDefault and preserves untouched overrides on reply', () {
      const explicitDefaultTicket = TicketSummary(
        id: 'T-def',
        shortName: 'T-def',
        phase: TicketPhase.personAnswer,
        permissionMode: 'default',
        effort: 'high',
      );
      expect(
        permissionOptionFromTicket(explicitDefaultTicket),
        SessionPermissionOption.defaultMode,
      );

      final resolved = resolveSessionControls(
        profiles: const [claudeProfile],
        roles: const [devRole],
        projects: const [],
        defaultRole: 'dev',
        draftText: '',
        openTicket: explicitDefaultTicket,
      );
      // Untouched controls must NOT emit clearPermissionMode or clearEffort.
      final untouched = resolveSessionOverridePayload(
        selectedPermission: SessionPermissionOption.profileDefault,
        selectedEffort: null,
        resolved: resolved,
        openTicket: explicitDefaultTicket,
        permissionTouched: false,
        effortTouched: false,
      );
      expect(untouched.permissionMode, isNull);
      expect(untouched.clearPermissionMode, isFalse);
      expect(untouched.effort, isNull);
      expect(untouched.clearEffort, isFalse);

      // Touching permission only clears permission without clearing effort.
      final clearPermOnly = resolveSessionOverridePayload(
        selectedPermission: SessionPermissionOption.profileDefault,
        selectedEffort: null,
        resolved: resolved,
        openTicket: explicitDefaultTicket,
        permissionTouched: true,
        effortTouched: false,
      );
      expect(clearPermOnly.clearPermissionMode, isTrue);
      expect(clearPermOnly.clearEffort, isFalse);
    });

    test('maps Codex options to sandboxPolicy and enforces ceiling', () {
      final resolved = resolveSessionControls(
        profiles: const [codexProfile],
        roles: const [codexRole],
        projects: const [],
        defaultRole: 'codex-dev',
        draftText: '',
      );

      expect(resolved.primaryAgent, 'codex');
      expect(resolved.allowedEfforts, kAllThinkingLevels);

      final byOpt = {for (final c in resolved.permissionChoices) c.option: c};
      expect(byOpt[SessionPermissionOption.acceptEdits]!.locked, isFalse);
      expect(byOpt[SessionPermissionOption.fullAccess]!.locked, isTrue);

      final payload = resolveSessionOverridePayload(
        selectedPermission: SessionPermissionOption.acceptEdits,
        selectedEffort: 'xhigh',
        resolved: resolved,
      );
      expect(payload.sandboxPolicy, 'workspace-write');
      expect(payload.permissionMode, isNull);
      expect(payload.effort, 'xhigh');
    });

    test(
      'Pi runtime exposes profileDefault + plan and all thinking levels',
      () {
        final resolved = resolveSessionControls(
          profiles: const [piProfile],
          roles: const [],
          projects: const [],
          draftText: '',
        );

        expect(resolved.primaryAgent, 'pi');
        expect(resolved.permissionChoices.map((c) => c.option).toList(), const [
          SessionPermissionOption.profileDefault,
          SessionPermissionOption.plan,
        ]);
        expect(resolved.allowedEfforts, kAllThinkingLevels);
      },
    );

    test('read-only reviewer role locks write-capable options and clears on revert', () {
      final resolved = resolveSessionControls(
        profiles: const [claudeProfile],
        roles: const [devRole, reviewerRole],
        projects: const [],
        defaultRole: 'reviewer',
        draftText: '',
      );

      expect(resolved.isReadOnlyTicket, isTrue);
      final byOpt = {for (final c in resolved.permissionChoices) c.option: c};
      expect(byOpt[SessionPermissionOption.plan]!.locked, isFalse);
      expect(byOpt[SessionPermissionOption.acceptEdits]!.locked, isTrue);

      const ticket = TicketSummary(
        id: 'T-1',
        shortName: 'T-1',
        phase: TicketPhase.personAnswer,
        permissionMode: 'plan',
        effort: 'high',
      );
      final clearPayload = resolveSessionOverridePayload(
        selectedPermission: SessionPermissionOption.profileDefault,
        selectedEffort: null,
        resolved: resolved,
        openTicket: ticket,
      );
      expect(clearPayload.clearPermissionMode, isTrue);
      expect(clearPayload.clearEffort, isTrue);
    });
  });

  group('ComposerSessionControls & WorkbenchComposer widget tests', () {
    testWidgets(
      'popover selects permission & effort, shortcuts cycle, and submit sends overrides',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final storage = ConnectionStorage(prefs);
        final transport = FakeTransport();
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
          storage: storage,
        );
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final sessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final controller = WorkbenchComposerController();
        addTearDown(() async {
          controller.dispose();
          await sessionBloc.close();
          await detailBloc.close();
          await boardCubit.close();
          await connBloc.close();
        });

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7700',
            token: 'tok',
          ),
        );
        await tester.pumpAndSettle();

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: boardCubit),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: sessionBloc),
            ],
            child: _wrapTestApp(
              WorkbenchComposer(
                controller: controller,
                conn: connBloc.state,
                gov: const GovernanceState(
                  roles: [devRole],
                  defaultRole: 'dev',
                  profiles: [claudeProfile],
                ),
                board: boardCubit.state,
                detail: detailBloc.state,
                session: sessionBloc.state,
                onJumpToMessage: (_) {},
                onMessageSent: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.permissionTrigger')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.effortTrigger')),
          findsOneWidget,
        );

        // Open permission popover and select acceptEdits.
        await tester.tap(
          find.byKey(const Key('shell.composer.permissionTrigger')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.permissionPopover')),
          findsOneWidget,
        );

        // Locked fullAccess row is shown with ceiling subtitle and cannot be selected.
        expect(
          find.byKey(const Key('shell.composer.permissionOption.fullAccess')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.composer.permissionOption.acceptEdits')),
        );
        await tester.pumpAndSettle();
        expect(
          controller.permissionOption,
          SessionPermissionOption.acceptEdits,
        );

        // Open effort popover and select high.
        await tester.tap(find.byKey(const Key('shell.composer.effortTrigger')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.composer.effortOption.high')),
        );
        await tester.pumpAndSettle();
        expect(controller.effort, 'high');

        // Type prompt and submit.
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'Implement feature',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(transport.calls, contains('instruct-permission:acceptEdits'));
        expect(transport.calls, contains('instruct-effort:high'));

        // Focus composer and verify Cmd/Ctrl+Shift+M and Cmd/Ctrl+Shift+E cycle.
        await tester.tap(find.byKey(const Key('shell.composerField')));
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyM);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyM);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyE);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyE);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();

        // acceptEdits -> profileDefault (skipping locked auto/fullAccess)
        expect(
          controller.permissionOption,
          SessionPermissionOption.profileDefault,
        );
        // high -> xhigh
        expect(controller.effort, 'xhigh');
      },
    );

    testWidgets(
      'TicketSessionOverrideBadges renders non-default overrides and hides when default',
      (tester) async {
        await tester.pumpWidget(
          _wrapTestApp(
            const TicketSessionOverrideBadges(
              ticket: TicketSummary(
                id: 'T-1',
                shortName: 'T-1',
                phase: TicketPhase.working,
                permissionMode: 'acceptEdits',
                effort: 'high',
              ),
            ),
          ),
        );
        expect(
          find.byKey(const Key('shell.rightPanel.permissionBadge')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.effortBadge')),
          findsOneWidget,
        );
        expect(find.text('自动编辑'), findsOneWidget);
        expect(find.text('高'), findsOneWidget);

        await tester.pumpWidget(
          _wrapTestApp(
            const TicketSessionOverrideBadges(
              ticket: TicketSummary(
                id: 'T-def',
                shortName: 'T-def',
                phase: TicketPhase.working,
                permissionMode: 'default',
              ),
            ),
          ),
        );
        expect(
          find.byKey(const Key('shell.rightPanel.permissionBadge')),
          findsOneWidget,
        );
        expect(find.text('标准权限'), findsOneWidget);

        await tester.pumpWidget(
          _wrapTestApp(
            const TicketSessionOverrideBadges(
              ticket: TicketSummary(
                id: 'T-2',
                shortName: 'T-2',
                phase: TicketPhase.working,
              ),
            ),
          ),
        );
        expect(
          find.byKey(const Key('shell.rightPanel.permissionBadge')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.effortBadge')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'main-session reply syncs ticket overrides and does not clear them when untouched',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final storage = ConnectionStorage(prefs);
        final transport = FakeTransport();
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
          storage: storage,
        );
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final sessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final controller = WorkbenchComposerController();
        addTearDown(() async {
          controller.dispose();
          await sessionBloc.close();
          await detailBloc.close();
          await boardCubit.close();
          await connBloc.close();
        });

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7700',
            token: 'tok',
          ),
        );
        await tester.pumpAndSettle();

        const ticket = TicketSummary(
          id: 'T-reply-1',
          shortName: 'T-reply-1',
          phase: TicketPhase.personAnswer,
          role: 'dev',
          permissionMode: 'plan',
          effort: 'high',
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: boardCubit),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: sessionBloc),
            ],
            child: _wrapTestApp(
              WorkbenchComposer(
                controller: controller,
                conn: connBloc.state,
                gov: const GovernanceState(
                  roles: [devRole],
                  defaultRole: 'dev',
                  profiles: [claudeProfile],
                ),
                board: const TicketBoardState(tickets: [ticket]),
                detail: detailBloc.state,
                session: sessionBloc.state,
                onJumpToMessage: (_) {},
                onMessageSent: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Select reply target for T-reply-1 in main session ('router' slot).
        controller.selectReplyTarget(
          const ComposerReplyTarget(
            conversationId: 10,
            author: 'dev',
            preview: 'Ready for review',
            ticketId: 'T-reply-1',
            defaultFork: false,
            isFork: false,
          ),
        );
        await tester.pumpAndSettle();

        // Controls sync immediately from the target ticket without marking touched.
        expect(controller.permissionOption, SessionPermissionOption.plan);
        expect(controller.effort, 'high');
        expect(controller.isPermissionTouched(), isFalse);
        expect(controller.isEffortTouched(), isFalse);

        // Reply without modifying controls: must NOT send clear* flags.
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'Looks good, continue',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(controller.lastSubmissionOverrides.clearPermissionMode, isFalse);
        expect(controller.lastSubmissionOverrides.clearSandboxPolicy, isFalse);
        expect(controller.lastSubmissionOverrides.clearEffort, isFalse);
        expect(transport.calls, isNot(contains('reply-permission:clear')));
        expect(transport.calls, isNot(contains('reply-effort:clear')));
      },
    );
  });
}
