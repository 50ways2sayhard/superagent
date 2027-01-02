import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

/// Waits until [bloc]'s state satisfies [test] (checking the current state first).
Future<S> _until<S>(BlocBase<S> bloc, bool Function(S) test) {
  if (test(bloc.state)) return Future.value(bloc.state);
  return bloc.stream.firstWhere(test).timeout(const Duration(seconds: 5));
}

class _RolesFailingTransport extends FakeTransport {
  @override
  Future<
    ({
      List<RoleView> roles,
      String? defaultRole,
      List<FleetProfileView> profiles,
      ModelCatalogView? models,
    })
  >
  roles() async {
    calls.add('roles');
    throw const SuperAgentApiException(500, 'roles exploded');
  }
}

class _TicketsFailingTransport extends FakeTransport {
  @override
  Future<List<TicketSummary>> tickets({
    bool includeArchived = false,
    List<String>? ticketIds,
  }) async {
    calls.add('tickets');
    throw const SuperAgentApiException(500, 'tickets exploded');
  }
}

class _RejectedAskTransport extends FakeTransport {
  @override
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
  }) async {
    calls.add('instruct:$text');
    return AskResult(
      disposition: 'dropped',
      triggerId: 'gui:instruct:$requestId',
    );
  }

  @override
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  }) async {
    calls.add('updates:$ref');
    if (ref.startsWith('gui:instruct:')) {
      return const TicketUpdatesSnapshot(
        outcome: 'dropped',
        reason: 'policy_denied',
        settled: true,
      );
    }
    return super.updates(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      waitMs: waitMs,
      includeInputs: includeInputs,
      includeMessages: includeMessages,
      inputsAfter: inputsAfter,
    );
  }
}

void main() {
  group('ConnectionBloc', () {
    late FakeTransport fakeTransport;

    setUp(() {
      fakeTransport = FakeTransport();
    });

    blocTest<ConnectionBloc, HubConnectionState>(
      'authenticates via whoami, loads status, and bumps syncGeneration',
      build: () => ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      ),
      act: (bloc) => bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      ),
      expect: () => [
        isA<HubConnectionState>().having(
          (s) => s.phase,
          'phase',
          HubConnectionPhase.connecting,
        ),
        isA<HubConnectionState>()
            .having((s) => s.phase, 'phase', HubConnectionPhase.connected)
            .having((s) => s.user?.login, 'user', 'alice')
            .having((s) => s.hubReachable, 'hubReachable', isTrue)
            .having((s) => s.syncGeneration, 'syncGeneration', 1),
      ],
    );

    test(
      'reads the Hub build identity unauthenticated, on connect and on refresh',
      () async {
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fakeTransport,
        );
        addTearDown(conn.close);

        // The connect page probes before any token exists.
        fakeTransport.currentHealth = const HubBuildInfo(
          commit: 'aaa1111',
          startedAt: 10,
        );
        conn.add(const ConnectionHubBuildProbed());
        final probed = await _until(conn, (s) => s.hubBuild != null);
        expect(probed.hubBuild?.commit, 'aaa1111');
        expect(probed.hubBuildUrl, ConnectionStorage.defaultHubUrl);

        // An unreachable Hub must not leave a stale version on screen.
        fakeTransport.healthError = const SuperAgentApiException(503, 'down');
        conn.add(const ConnectionHubBuildProbed());
        final cleared = await _until(conn, (s) => s.hubBuild == null);
        expect(cleared.hubBuildUrl, isNull);
        fakeTransport.healthError = null;

        fakeTransport.currentHealth = const HubBuildInfo(
          commit: 'bbb2222',
          dirty: true,
        );
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        final connected = await _until(conn, (s) => s.isConnected);
        expect(connected.hubBuild?.commit, 'bbb2222');
        expect(connected.hubBuild?.dirty, isTrue);
        expect(connected.hubBuildUrl, 'http://127.0.0.1:7788');

        // A refresh follows a Hub restart, so it re-reads which build answers.
        fakeTransport.currentHealth = const HubBuildInfo(commit: 'ccc3333');
        conn.add(const ConnectionRefreshed());
        final refreshed = await _until(
          conn,
          (s) => s.hubBuild?.commit == 'ccc3333',
        );
        expect(refreshed.hubBuildUrl, 'http://127.0.0.1:7788');
      },
    );

    test('TicketBoardCubit, TicketDetailBloc and MainSessionBloc sync on connect/refresh and reset on disconnect', () async {
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(board, (s) => s.tickets.length == 3);
      expect(detail.state.openTicketId, isNull);
      expect(fakeTransport.calls.where((c) => c == 'tickets').length, 1);

      board.searchChanged('shell');
      board.projectScopeChanged('acme/gui');
      expect(board.state.filteredTickets.map((t) => t.id), ['T-102']);

      fakeTransport.currentTickets = [fakeTransport.currentTickets.first];
      conn.add(const ConnectionRefreshed());
      await _until(board, (s) => s.tickets.length == 1);
      expect(conn.state.syncGeneration, 2);
      expect(fakeTransport.calls.where((c) => c == 'tickets').length, 2);

      conn.add(const ConnectionDisconnected());
      await _until(board, (s) => s.tickets.isEmpty);
      await _until(detail, (s) => s == const TicketDetailState());
      await _until(session, (s) => s == const MainSessionState());
      // Search & project filters survive a session reset.
      expect(board.state.searchQuery, 'shell');
      expect(board.state.selectedProjectScope, 'acme/gui');
    });

    test('TicketBoardCubit picks up a ticket the Hub pushes while the main conversation stays silent', () async {
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(board, (s) => s.tickets.length == 3);
      expect(
        board.state.filteredTickets
            .where((t) => t.phase.isInProgress)
            .map((t) => t.id),
        ['T-102'],
      );

      // The Router dispatched a role ticket (`ticket.created` + phase change):
      // only the pushed invalidation announces it, the main conversation stays
      // silent until the role reports minutes later.
      fakeTransport.currentTickets = [
        ...fakeTransport.currentTickets,
        const TicketSummary(
          id: 'T-201',
          shortName: 't-201',
          title: 'Diagnose the dynamic island display mode',
          role: 'plan_orchestrator',
          phase: TicketPhase.working,
        ),
      ];
      final callsBefore = fakeTransport.calls
          .where((c) => c == 'tickets')
          .length;
      fakeTransport.emitHubChange('ticket.created', ticketId: 'T-201');
      final pushed = await _until(board, (s) => s.byId('T-201') != null);
      expect(
        pushed.filteredTickets
            .where((t) => t.phase.isInProgress)
            .map((t) => t.id),
        ['T-102', 'T-201'],
      );
      expect(
        fakeTransport.calls.where((c) => c == 'tickets').length,
        callsBefore + 1,
      );

      // A change that names no ticket, and activity/conversation pushes that
      // never touch a list row, are other caches' business, not this list.
      fakeTransport.emitHubChange('roles');
      fakeTransport.emitHubChange('ticket.activity', ticketId: 'T-102');
      fakeTransport.emitHubChange('conversation', ticketId: 'T-102');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        fakeTransport.calls.where((c) => c == 'tickets').length,
        callsBefore + 1,
      );
    });

    test('TicketBoardCubit ignores a full list a poll derived from an older snapshot', () async {
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final board = TicketBoardCubit(connection: conn);
      addTearDown(() async {
        await board.close();
        await conn.close();
      });
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.isConnected);
      await board.refresh();
      await _until(board, (s) => s.tickets.length == 3);

      // A poll started here; a push refresh lands before the poll writes back.
      final pollVersion = board.listVersion;
      final pollSnapshot = board.state.tickets;
      fakeTransport.currentTickets = [
        ...fakeTransport.currentTickets,
        const TicketSummary(
          id: 'T-401',
          shortName: 't-401',
          phase: TicketPhase.working,
        ),
      ];
      fakeTransport.emitHubChange('ticket.created', ticketId: 'T-401');
      await _until(board, (s) => s.byId('T-401') != null);

      board.replaceTickets(pollSnapshot, ifVersion: pollVersion);
      expect(board.state.byId('T-401'), isNotNull);

      // A write derived from the current version still applies.
      board.replaceTickets(pollSnapshot, ifVersion: board.listVersion);
      expect(board.state.byId('T-401'), isNull);
    });

    test('TicketBoardCubit stops following hub.changed while disconnected and rebinds on reconnect', () async {
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(board, (s) => s.tickets.length == 3);

      conn.add(const ConnectionDisconnected());
      await _until(board, (s) => s.tickets.isEmpty);
      fakeTransport.currentTickets = const [
        TicketSummary(
          id: 'T-301',
          shortName: 't-301',
          phase: TicketPhase.working,
        ),
      ];
      fakeTransport.emitHubChange('ticket.created', ticketId: 'T-301');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(board.state.tickets, isEmpty);

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(board, (s) => s.byId('T-301') != null);
      fakeTransport.currentTickets = [
        ...fakeTransport.currentTickets,
        const TicketSummary(
          id: 'T-302',
          shortName: 't-302',
          phase: TicketPhase.workingQueued,
        ),
      ];
      fakeTransport.emitHubChange('ticket.phase_changed', ticketId: 'T-302');
      await _until(board, (s) => s.byId('T-302') != null);
    });

    test('a MainSessionBloc sync failure surfaces in ConnectionBloc.errorMessage without failing the connect', () async {
      final transport = _TicketsFailingTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      final s = await _until(conn, (s) => s.errorMessage != null);
      expect(s.phase, HubConnectionPhase.connected);
      expect(s.errorMessage, contains('tickets exploded'));
      expect(board.state.tickets, isEmpty);
    });

    test('MainSessionBloc coordinates with TicketDetailBloc on reply and preserves outcomeError when switching to Router mode', () async {
      final transport = _RejectedAskTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(board, (s) => s.tickets.isNotEmpty);

      // Open T-101 and submit a reply through MainSessionBloc: it should
      // trigger TicketDetailBloc to reload T-101's messages.
      detail.add(const TicketPanelOpened('T-101'));
      await _until(detail, (s) => s.inputs.isNotEmpty);
      session.add(
        const MainSessionReplySubmitted(
          ticketId: 'T-101',
          text: 'check edge case',
        ),
      );
      final refreshed = await _until(
        detail,
        (s) => s.messages.any((m) => m.body.contains('check edge case')),
      );
      expect(refreshed.openTicketId, 'T-101');
      expect(session.state.sending, isFalse);

      // Submitting an ask keeps the Right Panel ticket open and surfaces
      // the ask's outcomeError on the banner without dropping it.
      session.add(const MainSessionAskSubmitted(text: 'do forbidden thing'));
      final errState = await _until(conn, (s) => s.errorMessage != null);
      expect(detail.state.openTicketId, 'T-101');
      expect(errState.errorMessage, contains('policy_denied'));
      expect(
        session.state.routerHistory.single.outcomeError,
        contains('policy_denied'),
      );
    });

    test('GovernanceBloc loads roles, profiles and projects after ConnectionRequested', () async {
      fakeTransport.currentProjects = const [
        ProjectView(name: 'app', kind: 'local', path: '/tmp/app'),
      ];
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final gov = GovernanceBloc(connection: conn);
      addTearDown(() async {
        await gov.close();
        await conn.close();
      });
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      final s = await _until(gov, (s) => s.roles.isNotEmpty);
      expect(s.profiles.length, 1);
      expect(s.roles.map((r) => r.name), ['coder', 'reviewer']);
      expect(s.projects.map((p) => p.name), ['app']);
      expect(
        s.projectScopesWith(fakeTransport.currentTickets),
        containsAll(['app', 'acme/app']),
      );
    });

    test('GovernanceBloc saves, renames, and deletes local executor profiles and syncs roles', () async {
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final gov = GovernanceBloc(connection: conn);
      addTearDown(() async {
        await gov.close();
        await conn.close();
      });
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(gov, (s) => s.profiles.length == 1);

      const created = FleetProfileView(
        id: 'claude-opus',
        agent: 'claude_code',
        providerKind: 'approved_saas',
        providerName: 'anthropic',
        model: 'opus',
        satisfies: ['coder.high'],
        capabilities: ['tools:write', 'network:git'],
      );
      gov.add(const GovernanceProfileSaved(profile: created));
      final afterAdd = await _until(
        gov,
        (s) => s.profiles.any((p) => p.id == 'claude-opus'),
      );
      expect(afterAdd.saveError, isNull);
      expect(fakeTransport.calls, contains('profiles/save:claude-opus'));

      // Renaming an executor updates referencing roles returned by the Hub.
      const renamed = FleetProfileView(
        id: 'claude-main',
        agent: 'claude_code',
        providerKind: 'approved_saas',
        providerName: 'anthropic',
        model: 'opus',
        satisfies: ['coder.high'],
        capabilities: ['tools:write', 'network:git'],
      );
      gov.add(
        const GovernanceProfileSaved(
          profile: renamed,
          renameFrom: 'claude-high',
        ),
      );
      final afterRename = await _until(
        gov,
        (s) => s.profiles.any((p) => p.id == 'claude-main'),
      );
      expect(afterRename.roles.firstWhere((r) => r.name == 'coder').workers, [
        'claude-main',
      ]);

      // Deleting a referenced profile surfaces a 409 error via ConnectionBloc.
      gov.add(const GovernanceProfileDeleted('claude-main'));
      final errState = await _until(conn, (s) => s.errorMessage != null);
      expect(errState.errorMessage, contains('referenced by role'));

      // Deleting an unreferenced profile succeeds.
      gov.add(const GovernanceProfileDeleted('claude-opus'));
      final afterDelete = await _until(
        gov,
        (s) => !s.profiles.any((p) => p.id == 'claude-opus'),
      );
      expect(afterDelete.profiles.map((p) => p.id), ['claude-main']);
    });

    test('GovernanceBloc loads and updates main session model', () async {
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final gov = GovernanceBloc(connection: conn);
      addTearDown(() async {
        await gov.close();
        await conn.close();
      });
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      final initial = await _until(gov, (s) => s.mainSessionModel != null);
      expect(initial.mainSessionConfigurable, isTrue);
      expect(initial.mainSessionModel?.fullId, 'anthropic/claude-sonnet-5-5');

      const nextModel = MainSessionModelView(
        provider: 'local-gateway',
        modelId: 'gemini-3-pro',
      );
      gov.add(const GovernanceMainSessionModelSaved(nextModel));
      final saved = await _until(gov, (s) => s.mainSessionModel == nextModel);
      expect(saved.saveError, isNull);
      expect(
        fakeTransport.calls,
        contains('main-session/save:local-gateway/gemini-3-pro'),
      );

      fakeTransport.saveMainSessionError = const SuperAgentApiException(
        400,
        'unknown model local-gateway/bad',
      );
      gov.add(
        const GovernanceMainSessionModelSaved(
          MainSessionModelView(provider: 'local-gateway', modelId: 'bad'),
        ),
      );
      final err = await _until(gov, (s) => s.saveError != null);
      expect(err.saveError, contains('unknown model local-gateway/bad'));
    });

    test(
      'GovernanceBloc reloads on refresh and resets on disconnect',
      () async {
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fakeTransport,
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() async {
          await gov.close();
          await conn.close();
        });
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await _until(gov, (s) => s.roles.length == 2);
        expect(fakeTransport.calls.where((c) => c == 'roles').length, 1);

        fakeTransport.currentRoles = [fakeTransport.currentRoles.first];
        conn.add(const ConnectionRefreshed());
        await _until(gov, (s) => s.roles.length == 1);
        expect(conn.state.syncGeneration, 2);
        expect(fakeTransport.calls.where((c) => c == 'roles').length, 2);

        conn.add(const ConnectionDisconnected());
        final reset = await _until(gov, (s) => s.roles.isEmpty);
        expect(reset, const GovernanceState());
      },
    );

    test('GovernanceBloc hot-reloads when the Hub pushes governance hub.changed events', () async {
      fakeTransport.currentProjects = const [
        ProjectView(name: 'app', kind: 'local', path: '/tmp/app'),
      ];
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final gov = GovernanceBloc(connection: conn);
      addTearDown(() async {
        await gov.close();
        await conn.close();
      });
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(gov, (s) => s.projects.length == 1);
      expect(fakeTransport.calls.where((c) => c == 'projects').length, 1);

      // The Router (or another client) adds a project and a role server-side:
      // the pushed invalidation must refresh the bloc without a reconnect.
      fakeTransport.currentProjects = const [
        ProjectView(name: 'app', kind: 'local', path: '/tmp/app'),
        ProjectView(
          name: 'plan_orchestrator',
          kind: 'local',
          path: '/tmp/plan_orchestrator',
        ),
      ];
      fakeTransport.emitHubChange('projects');
      final s = await _until(gov, (s) => s.projects.length == 2);
      expect(s.projects.map((p) => p.name), ['app', 'plan_orchestrator']);
      expect(fakeTransport.calls.where((c) => c == 'projects').length, 2);

      fakeTransport.currentRoles = [fakeTransport.currentRoles.first];
      fakeTransport.emitHubChange('roles');
      await _until(gov, (s) => s.roles.length == 1);

      // Ticket-scoped or unrelated kinds must not trigger a governance reload.
      final rolesCalls = fakeTransport.calls.where((c) => c == 'roles').length;
      fakeTransport.emitHubChange('ticket', ticketId: 'T-1');
      fakeTransport.emitHubChange('cli_message');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(fakeTransport.calls.where((c) => c == 'roles').length, rolesCalls);
    });

    test('a governance load failure surfaces in ConnectionBloc.errorMessage without failing the connect', () async {
      final transport = _RolesFailingTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final gov = GovernanceBloc(connection: conn);
      addTearDown(() async {
        await gov.close();
        await conn.close();
      });
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      final s = await _until(conn, (s) => s.errorMessage != null);
      expect(s.phase, HubConnectionPhase.connected);
      expect(s.errorMessage, contains('roles exploded'));
      expect(gov.state.roles, isEmpty);
    });

    test(
      'InsightsBloc loads decisions and usage, and records a new decision',
      () async {
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fakeTransport,
        );
        final insights = InsightsBloc(connection: conn);
        addTearDown(() async {
          await insights.close();
          await conn.close();
        });
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        insights.add(const InsightsDecisionsStageActivated());
        insights.add(
          const InsightsObservabilityTabActivated(ObservabilitySubTab.overview),
        );
        await _until(
          insights,
          (s) => s.decisionLog.length == 1 && s.hasUsageLoaded,
        );
        expect(fakeTransport.calls, contains('usage'));

        insights.add(
          const InsightsDecisionAdded(
            kind: 'decided',
            topic: 'Split blocs',
            quote: 'One bloc per nav area',
          ),
        );
        final s = await _until(insights, (s) => s.decisionLog.length == 2);
        expect(s.decisionLog.last.topic, 'Split blocs');
        expect(
          fakeTransport.calls,
          contains('decision-log/add:decided:Split blocs'),
        );

        conn.add(const ConnectionDisconnected());
        await _until(insights, (s) => s.decisionLog.isEmpty);
      },
    );

    test('InsightsBloc loads memories, hot-reloads on hub.changed(memory), and handles save/promote/dismiss/delete', () async {
      fakeTransport.currentMemories = [
        const MemoryEntryView(
          id: 41,
          horizon: 'short',
          scopeKind: 'plan',
          scopeId: '7',
          trust: 'note',
          key: 'verify.device',
          abstractText: 'iPhone 16',
          promotionProposal: MemoryPromotionProposal(
            targetScopeKind: 'project',
            targetScopeId: 'acme/ios',
            key: 'verify.device',
            abstractText: '统一使用真机 iPhone 16',
            reason: '通用约束',
          ),
        ),
      ];
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final insights = InsightsBloc(connection: conn);
      addTearDown(() async {
        await insights.close();
        await conn.close();
      });
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      insights.add(const InsightsDecisionsStageActivated());
      final loaded = await _until(
        insights,
        (s) => s.hasDecisionsLoaded && s.memories.length == 1,
      );
      expect(loaded.pendingPromotionCount, 1);
      expect(loaded.standardKeys, isNotEmpty);

      // Save new memory
      insights.add(
        const InsightsMemorySaved(
          horizon: 'long',
          scopeKind: 'global',
          key: 'git.push_policy',
          abstractText: '仅本地提交，禁止自动 push',
        ),
      );
      final afterSave = await _until(
        insights,
        (s) => s.memories.any((m) => m.key == 'git.push_policy'),
      );
      expect(
        fakeTransport.calls,
        contains('memories/save:global:git.push_policy'),
      );

      // Remote push via hub.changed reloads quietly
      fakeTransport.currentMemories = [
        ...fakeTransport.currentMemories,
        const MemoryEntryView(
          id: 99,
          horizon: 'long',
          scopeKind: 'role',
          scopeId: 'coder',
          trust: 'confirmed',
          key: 'git.commit_style',
          abstractText: 'Conventional Commits',
        ),
      ];
      fakeTransport.emitHubChange('memory', memoryId: 99);
      final afterWs = await _until(
        insights,
        (s) => s.memories.any((m) => m.id == 99),
      );
      expect(afterWs.memories.length, afterSave.memories.length + 1);

      // Promote pending candidate #41 -> decrements pendingPromotionCount and creates project memory
      insights.add(const InsightsMemoryPromoted(id: 41));
      final afterPromote = await _until(
        insights,
        (s) => s.pendingPromotionCount == 0,
      );
      expect(
        afterPromote.memories.any(
          (m) =>
              m.scopeKind == 'project' &&
              m.scopeId == 'acme/ios' &&
              m.trust == 'confirmed',
        ),
        isTrue,
      );

      // Delete #99
      insights.add(const InsightsMemoryDeleted(99));
      await _until(insights, (s) => !s.memories.any((m) => m.id == 99));
      expect(fakeTransport.calls, contains('memories/delete:99'));
    });

    blocTest<ConnectionBloc, HubConnectionState>(
      'marks Hub unreachable when the health probe fails and refreshes data on recovery',
      build: () => ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      ),
      act: (bloc) async {
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await bloc.stream.firstWhere(
          (s) => s.phase == HubConnectionPhase.connected,
        );
        fakeTransport.statusError = const SuperAgentApiException(
          503,
          'network error',
        );
        bloc.add(const ConnectionHealthCheckTicked());
        await bloc.stream.firstWhere((s) => !s.hubReachable);
        fakeTransport.statusError = null;
        bloc.add(const ConnectionHealthCheckTicked());
        await bloc.stream.firstWhere((s) => s.hubReachable);
      },
      expect: () => [
        isA<HubConnectionState>().having(
          (s) => s.phase,
          'phase',
          HubConnectionPhase.connecting,
        ),
        isA<HubConnectionState>()
            .having((s) => s.phase, 'phase', HubConnectionPhase.connected)
            .having((s) => s.hubReachable, 'hubReachable', isTrue),
        isA<HubConnectionState>().having(
          (s) => s.hubReachable,
          'hubReachable',
          isFalse,
        ),
        isA<HubConnectionState>()
            .having((s) => s.hubReachable, 'hubReachable', isFalse)
            .having((s) => s.checkingHealth, 'checkingHealth', isTrue),
        isA<HubConnectionState>()
            .having((s) => s.hubReachable, 'hubReachable', isTrue)
            .having((s) => s.checkingHealth, 'checkingHealth', isFalse)
            .having((s) => s.syncGeneration, 'syncGeneration', 1),
        // The recovery refresh bumps syncGeneration so sibling blocs
        // (governance, insights) reload too.
        isA<HubConnectionState>()
            .having((s) => s.hubReachable, 'hubReachable', isTrue)
            .having((s) => s.syncGeneration, 'syncGeneration', 2),
      ],
      wait: const Duration(milliseconds: 100),
      verify: (_) {
        // Recovery triggered ConnectionRefreshed: status() ran at connect,
        // failed probe, recovered probe, and the recovery refresh.
        expect(
          fakeTransport.calls.where((c) => c == 'status').length,
          greaterThanOrEqualTo(4),
        );
      },
    );

    test('health probe recovery causes MainSessionBloc and TicketBoardCubit to reload tickets', () async {
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(board, (s) => s.tickets.length == 3);
      fakeTransport.statusError = const SuperAgentApiException(
        503,
        'network error',
      );
      conn.add(const ConnectionHealthCheckTicked());
      await _until(conn, (s) => !s.hubReachable);

      fakeTransport.statusError = null;
      fakeTransport.currentTickets = [fakeTransport.currentTickets.first];
      conn.add(const ConnectionHealthCheckTicked());
      await _until(board, (s) => s.tickets.length == 1);
      expect(conn.state.hubReachable, isTrue);
      expect(conn.state.syncGeneration, 2);
      expect(
        fakeTransport.calls.where((c) => c == 'tickets').length,
        greaterThanOrEqualTo(2),
      );
    });

    test('persistent WebSocket degradation stops 10s health ticks from reloading views and triggers one catch-up sync on recovery', () async {
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      fakeTransport.shouldFailWebSocketConnect = true;
      fakeTransport.isWebSocketConnected = false;

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(
        conn,
        (s) =>
            s.isConnected &&
            s.webSocketState == WebSocketConnectionState.degraded,
      );
      await _until(board, (s) => s.tickets.length == 3);
      expect(conn.state.isRealtimeDegraded, isTrue);

      final initialSyncGen = conn.state.syncGeneration;
      final initialTicketLoads = fakeTransport.calls
          .where((c) => c == 'tickets')
          .length;

      // Repeated health ticks while HTTP succeeds and WS remains degraded
      // must NOT bump syncGeneration or reload synced views.
      for (var i = 0; i < 3; i++) {
        conn.add(const ConnectionHealthCheckTicked());
        await pumpEventQueue();
      }
      expect(conn.state.hubReachable, isTrue);
      expect(conn.state.webSocketState, WebSocketConnectionState.degraded);
      expect(conn.state.syncGeneration, initialSyncGen);
      expect(
        fakeTransport.calls.where((c) => c == 'tickets').length,
        initialTicketLoads,
      );

      // Manual refresh still works immediately while WS is degraded.
      conn.add(const ConnectionRefreshed());
      await _until(conn, (s) => s.syncGeneration == initialSyncGen + 1);
      await pumpEventQueue();
      expect(conn.state.webSocketState, WebSocketConnectionState.degraded);

      final preRecoverySyncGen = conn.state.syncGeneration;
      final preRecoveryTicketLoads = fakeTransport.calls
          .where((c) => c == 'tickets')
          .length;

      // When WebSocket transitions back to connected, ConnectionBloc triggers
      // exactly one catch-up refresh so views receive missed updates.
      fakeTransport.shouldFailWebSocketConnect = false;
      fakeTransport.currentTickets = [fakeTransport.currentTickets.first];
      fakeTransport.setWebSocketState(WebSocketConnectionState.connected);

      await _until(
        conn,
        (s) =>
            s.webSocketState == WebSocketConnectionState.connected &&
            s.syncGeneration == preRecoverySyncGen + 1,
      );
      await _until(board, (s) => s.tickets.length == 1);
      expect(conn.state.isRealtimeDegraded, isFalse);
      expect(
        fakeTransport.calls.where((c) => c == 'tickets').length,
        preRecoveryTicketLoads + 1,
      );
    });

    test('TicketDetailBloc activity poll appends new run steps and replies to the open ticket', () async {
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      addTearDown(() async {
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.isConnected);

      detail.add(const TicketPanelOpened('T-102'));
      await _until(detail, (s) => s.inputs.isNotEmpty);
      fakeTransport.ticketActivity['T-102'] = [
        const TicketActivity(
          id: 1,
          assignmentId: 'A-1',
          kind: 'text',
          text: 'reading the diff',
          at: 3100,
        ),
        const TicketActivity(
          id: 2,
          assignmentId: 'A-1',
          kind: 'tool',
          text: 'Bash',
          at: 3200,
        ),
      ];
      fakeTransport.ticketMessages['T-102'] = [
        ...fakeTransport.ticketMessages['T-102']!,
        const TicketMessage(id: 9, body: 'Still on it', at: 3300),
      ];
      detail.add(const TicketDetailPolled());
      final updated = await _until(detail, (s) => s.activity.length == 2);

      expect(updated.activity.length, 2);
      expect(updated.activity.last.text, 'Bash');
      expect(updated.messages.map((m) => m.id), containsAll(<int>[3, 9]));
      expect(board.state.activitiesFor('T-102').length, 2);
    });

    test(
      'TicketDetailBloc activity poll is a no-op while no ticket is open',
      () async {
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fakeTransport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        addTearDown(() async {
          await detail.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await _until(conn, (s) => s.isConnected);
        fakeTransport.calls.clear();
        detail.add(const TicketDetailPolled());
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(fakeTransport.calls, isNot(contains('updates:T-102')));
        expect(fakeTransport.calls, isNot(contains('updates:T-101')));
      },
    );

    blocTest<ConnectionBloc, HubConnectionState>(
      'surfaces 401 error when token is rejected',
      build: () {
        fakeTransport.shouldFailAuth = true;
        return ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fakeTransport,
        );
      },
      act: (bloc) => bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'invalid',
        ),
      ),
      expect: () => [
        isA<HubConnectionState>().having(
          (s) => s.phase,
          'phase',
          HubConnectionPhase.connecting,
        ),
        isA<HubConnectionState>()
            .having((s) => s.phase, 'phase', HubConnectionPhase.error)
            .having((s) => s.errorMessage, 'errorMessage', contains('401')),
      ],
    );
  });

  group('Archive lifecycle & ShellLayoutCubit', () {
    test('TicketDetailBloc archives and unarchives a ticket and updates board phase', () async {
      final fakeTransport = FakeTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fakeTransport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      addTearDown(() async {
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.isConnected);
      await board.refresh();
      expect(board.state.tickets, isNotEmpty);

      detail.add(const TicketPanelOpened('T-101'));
      await _until(
        detail,
        (s) => s.openTicketId == 'T-101' && s.inputs.isNotEmpty,
      );

      detail.add(
        const TicketArchiveRequested(ticketId: 'T-101', reason: 'looks good'),
      );
      await _until(detail, (s) => s.ticket?.phase == TicketPhase.archived);
      expect(fakeTransport.calls, contains('archive:T-101'));
      expect(board.state.byId('T-101')?.archivedReason, 'looks good');

      detail.add(const TicketUnarchiveRequested(ticketId: 'T-101'));
      await _until(detail, (s) => s.ticket?.phase == TicketPhase.ended);
      expect(fakeTransport.calls, contains('unarchive:T-101'));
      expect(board.state.byId('T-101')?.endedReason, 'closed');
      expect(board.state.byId('T-101')?.archivedReason, isNull);
    });

    test('ShellLayoutCubit toggles snoozedTicketsExpanded', () async {
      final cubit = ShellLayoutCubit();
      addTearDown(cubit.close);

      expect(cubit.state.snoozedTicketsExpanded, isFalse);
      cubit.toggleSnoozedTickets();
      expect(cubit.state.snoozedTicketsExpanded, isTrue);
      cubit.toggleSnoozedTickets();
      expect(cubit.state.snoozedTicketsExpanded, isFalse);
    });

    test('MainSessionBloc surfaces eval_failed error when async polling observes routing failure and skips re-polling settled failures', () async {
      var failEvalNow = false;
      var updateCalls = 0;
      final transport = _DelayedEvalFailTransport(
        shouldFail: () => failEvalNow,
        onUpdates: () => updateCalls++,
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.isConnected);

      session.add(const MainSessionAskSubmitted(text: 'do something'));
      await _until(session, (s) => s.routerHistory.isNotEmpty && !s.sending);
      expect(session.state.routerHistory.single.outcomeError, isNull);
      expect(conn.state.errorMessage, isNull);

      failEvalNow = true;
      session.add(const MainSessionPolled());
      final errState = await _until(conn, (s) => s.errorMessage != null);
      expect(errState.errorMessage, contains('主会话分单失败'));
      expect(errState.errorMessage, contains('模型服务异常'));
      expect(errState.errorMessage, isNot(contains('model_error')));
      expect(errState.errorMessage, contains('429 quota exceeded'));
      expect(
        session.state.routerHistory.single.outcomeError,
        contains('429 quota exceeded'),
      );

      final callsBeforeSecondPoll = updateCalls;
      session.add(const MainSessionPolled());
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(updateCalls, callsBeforeSecondPoll);
    });

    test('MainSessionBloc prunes legacy stored eval_failed routerHistory on connect and drops settled failures once Hub conversation records them', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      const hubUrl = 'http://127.0.0.1:7788';
      await storage.saveRouterHistory(hubUrl, const [
        RouterChatEntry(
          requestId: 'req-stale-429',
          triggerId: 'gui:instruct:req-stale-429',
          text: 'two days ago failed prompt',
          disposition: 'queued',
          outcomeError: '主会话分单失败 (model_error): 429',
          at: 1000,
        ),
      ]);

      var failEvalNow = false;
      final transport = _HubPersistedEvalFailTransport(
        shouldFail: () => failEvalNow,
      );
      final conn = ConnectionBloc(
        storage: storage,
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(const ConnectionRequested(hubUrl: hubUrl, token: 'tok-alice'));
      await _until(session, (s) => s.initialLoaded);
      // Legacy stored eval_failed card is pruned on connect and cleaned from storage.
      expect(session.state.routerHistory, isEmpty);
      expect(storage.loadRouterHistory(hubUrl), isEmpty);

      // Submit a new ask; while queued it lives in routerHistory.
      session.add(
        const MainSessionAskSubmitted(
          text: 'trigger async failure',
          requestId: 'req-live-fail',
        ),
      );
      await _until(session, (s) => s.routerHistory.isNotEmpty && !s.sending);
      expect(session.state.routerHistory.single.requestId, 'req-live-fail');

      // Hub fails eval and writes a router status:'failed' bubble to conversation.
      failEvalNow = true;
      session.add(const MainSessionPolled());
      final errState = await _until(conn, (s) => s.errorMessage != null);
      expect(errState.errorMessage, contains('429 quota exceeded'));
      await _until(session, (s) => s.routerHistory.isEmpty);
      expect(
        session.state.conversationItems.any(
          (c) =>
              c.isRouter &&
              c.status == 'failed' &&
              c.triggerId == 'gui:instruct:req-live-fail',
        ),
        isTrue,
      );
      expect(storage.loadRouterHistory(hubUrl), isEmpty);
    });

    test('MainSessionBloc prunes routerHistory when Hub emits a status-null router clarification reply', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      const hubUrl = 'http://127.0.0.1:7789';

      var clarifiedNow = false;
      final transport = _HubRouterClarifyTransport(
        shouldClarify: () => clarifiedNow,
      );
      final conn = ConnectionBloc(
        storage: storage,
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(const ConnectionRequested(hubUrl: hubUrl, token: 'tok-alice'));
      await _until(session, (s) => s.initialLoaded);

      session.add(
        const MainSessionAskSubmitted(text: 'commit', requestId: 'req-clarify'),
      );
      await _until(session, (s) => s.routerHistory.isNotEmpty && !s.sending);
      expect(session.state.routerHistory.single.requestId, 'req-clarify');

      clarifiedNow = true;
      session.add(const MainSessionPolled());
      await _until(session, (s) => s.routerHistory.isEmpty);
      expect(
        session.state.conversationItems.any(
          (c) =>
              c.isRouter &&
              c.status == null &&
              c.triggerId == 'gui:instruct:req-clarify' &&
              c.text.contains('请确认你要 commit 哪张工单'),
        ),
        isTrue,
      );
    });

    test('MainSessionBloc loads latest initialPageSize items first, prepends olderPageSize batches via before, and preserves them across refresh', () async {
      final transport = FakeTransport(
        initialConversation: [
          for (var i = 1; i <= 12; i++)
            ConversationItemView(
              id: i,
              speaker: i.isOdd ? 'person' : 'router',
              author: i.isOdd ? 'alice' : 'router',
              text: 'msg-$i',
              at: i * 100,
            ),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
        initialPageSize: 5,
        olderPageSize: 4,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(session, (s) => s.initialLoaded);
      expect(session.state.conversationItems.map((c) => c.id), [
        8,
        9,
        10,
        11,
        12,
      ]);
      expect(session.state.conversationCursor, 12);
      expect(session.state.hasMoreOlder, isTrue);
      expect(session.state.remainingOlderCount, 7);
      expect(transport.calls, contains('conversation:0:limit=5'));

      // Request older page #1 (and verify duplicate concurrent requests are ignored).
      session.add(const MainSessionOlderRequested());
      session.add(const MainSessionOlderRequested());
      await _until(
        session,
        (s) => !s.loadingOlder && s.conversationItems.length == 9,
      );
      expect(session.state.conversationItems.map((c) => c.id), [
        4,
        5,
        6,
        7,
        8,
        9,
        10,
        11,
        12,
      ]);
      expect(session.state.conversationCursor, 12);
      expect(session.state.hasMoreOlder, isTrue);
      expect(session.state.remainingOlderCount, 3);
      expect(
        transport.calls.where((c) => c == 'conversation:before=8:limit=4'),
        hasLength(1),
      );

      // Request older page #2 -> hits start of history (hasMoreOlder = false).
      session.add(const MainSessionOlderRequested());
      await _until(
        session,
        (s) => !s.loadingOlder && s.conversationItems.length == 12,
      );
      expect(session.state.conversationItems.map((c) => c.id), [
        for (var i = 1; i <= 12; i++) i,
      ]);
      expect(session.state.hasMoreOlder, isFalse);
      expect(session.state.remainingOlderCount, 0);

      // ConnectionRefreshed appends only newer items without dropping loaded older pages.
      transport.currentConversation = [
        ...transport.currentConversation,
        const ConversationItemView(
          id: 13,
          speaker: 'person',
          author: 'alice',
          text: 'msg-13',
          at: 1300,
        ),
      ];
      conn.add(const ConnectionRefreshed());
      await _until(session, (s) => s.conversationCursor == 13);
      expect(session.state.conversationItems.length, 13);
      expect(session.state.conversationItems.first.id, 1);
      expect(session.state.conversationItems.last.id, 13);
      expect(session.state.remainingOlderCount, 0);
    });

    test('MainSessionBloc re-reads a loaded question card when the Hub settles it and pushes a question change', () async {
      const pendingCard = QuestionCardMeta(
        questionId: 'Q-stale',
        callerKind: 'role',
        role: 'coder',
        ticketId: 'T-101',
        title: '本单下一步？',
        status: 'pending',
        questions: [
          QuestionItemMeta(
            id: 'q1',
            prompt: '下一步？',
            options: [QuestionOptionMeta(key: 'A', label: '保持现状')],
          ),
        ],
      );
      final transport = FakeTransport(
        initialConversation: const [
          ConversationItemView(
            id: 1,
            speaker: 'person',
            author: 'alice',
            text: '排查文字对齐',
            at: 100,
          ),
          ConversationItemView(
            id: 2,
            speaker: 'role',
            author: 'coder',
            role: 'coder',
            ticketId: 'T-101',
            status: 'waiting',
            text: '本单下一步？',
            at: 200,
            questionCard: pendingCard,
          ),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(session, (s) => s.initialLoaded);
      expect(
        session.state.conversationItems
            .firstWhere((c) => c.id == 2)
            .questionCard
            ?.status,
        'pending',
      );

      // The Hub settled the question outside this client (the ticket ended),
      // so the row now hydrates to `dismissed` and the Hub pushes a
      // `question` change. The cursor poll never revisits a loaded row.
      transport.currentConversation = [
        transport.currentConversation.first,
        const ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-101',
          status: 'waiting',
          text: '本单下一步？',
          at: 200,
          questionCard: QuestionCardMeta(
            questionId: 'Q-stale',
            callerKind: 'role',
            role: 'coder',
            ticketId: 'T-101',
            title: '本单下一步？',
            status: 'dismissed',
            questions: [
              QuestionItemMeta(
                id: 'q1',
                prompt: '下一步？',
                options: [QuestionOptionMeta(key: 'A', label: '保持现状')],
              ),
            ],
          ),
        ),
      ];
      transport.emitHubChange(
        'question',
        ticketId: 'T-101',
        questionId: 'Q-stale',
        to: 'main',
      );

      final settled = await _until(
        session,
        (s) =>
            s.conversationItems
                .firstWhere((c) => c.id == 2)
                .questionCard
                ?.status ==
            'dismissed',
      );
      expect(settled.conversationItems.map((c) => c.id), [
        1,
        2,
      ], reason: 're-reading loaded rows must not drop or reorder them');
      expect(
        transport.calls,
        contains('conversation:before=3:limit=1'),
        reason: 'the row carrying the card is re-read by id, not by cursor',
      );

      // A question this client never loaded must not trigger a re-read.
      transport.emitHubChange(
        'question',
        questionId: 'Q-elsewhere',
        to: 'main',
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        transport.calls.where((c) => c.startsWith('conversation:before')),
        ['conversation:before=3:limit=1'],
        reason: 'an unloaded question must not cost a request',
      );
    });

    test('MainSessionBloc never lets a stale re-read put a settled question card back to pending', () async {
      const settledCard = QuestionCardMeta(
        questionId: 'Q-answered',
        callerKind: 'role',
        role: 'coder',
        ticketId: 'T-101',
        title: '本单下一步？',
        status: 'answered',
        answeredBy: 'alice',
        answeredAt: 300,
        answers: [
          QuestionAnswerMeta(questionId: 'q1', selectedKeys: ['A']),
        ],
        questions: [
          QuestionItemMeta(
            id: 'q1',
            prompt: '下一步？',
            options: [QuestionOptionMeta(key: 'A', label: '保持现状')],
          ),
        ],
      );
      final transport = FakeTransport(
        initialConversation: const [
          ConversationItemView(
            id: 2,
            speaker: 'role',
            author: 'coder',
            role: 'coder',
            ticketId: 'T-101',
            status: 'waiting',
            text: '本单下一步？',
            at: 200,
            questionCard: settledCard,
          ),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(session, (s) => s.initialLoaded);

      // A re-read serialized before this client's own answer committed still
      // reports the row as `pending`: it must not undo the settled card.
      transport.currentConversation = const [
        ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-101',
          status: 'waiting',
          text: '本单下一步？',
          at: 200,
          questionCard: QuestionCardMeta(
            questionId: 'Q-answered',
            callerKind: 'role',
            role: 'coder',
            ticketId: 'T-101',
            title: '本单下一步？',
            status: 'pending',
            questions: [
              QuestionItemMeta(
                id: 'q1',
                prompt: '下一步？',
                options: [QuestionOptionMeta(key: 'A', label: '保持现状')],
              ),
            ],
          ),
        ),
      ];
      transport.emitHubChange(
        'question',
        ticketId: 'T-101',
        questionId: 'Q-answered',
        to: 'main',
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(
        session.state.conversationItems
            .firstWhere((c) => c.id == 2)
            .questionCard
            ?.status,
        'answered',
      );
      expect(
        session.state.conversationItems
            .firstWhere((c) => c.id == 2)
            .questionCard
            ?.answers,
        const [
          QuestionAnswerMeta(questionId: 'q1', selectedKeys: ['A']),
        ],
      );
    });

    test('TicketDetailBloc clears stale ticket data immediately on switch and handles TicketStopRequested', () async {
      final t102Gate = Completer<void>();
      final transport = _GatedMessagesTransport(
        ticketId: 'T-102',
        gate: t102Gate.future,
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      addTearDown(() async {
        if (!t102Gate.isCompleted) t102Gate.complete();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.isConnected);
      await board.refresh();
      await _until(board, (s) => s.tickets.isNotEmpty);

      detail.add(const TicketPanelOpened('T-101'));
      await _until(
        detail,
        (s) =>
            s.openTicketId == 'T-101' && !s.isLoading && s.messages.isNotEmpty,
      );

      // Switching to T-102 while its fetch is in flight immediately clears T-101's data.
      detail.add(const TicketPanelOpened('T-102'));
      final loadingState = await _until(
        detail,
        (s) => s.openTicketId == 'T-102' && s.isLoading,
      );
      expect(loadingState.messages, isEmpty);
      expect(loadingState.inputs, isEmpty);
      expect(loadingState.activity, isEmpty);
      expect(loadingState.trace, isEmpty);

      t102Gate.complete();
      final loadedState = await _until(
        detail,
        (s) => s.openTicketId == 'T-102' && !s.isLoading,
      );
      expect(loadedState.messages, isNotEmpty);

      detail.add(const TicketStopRequested(ticketId: 'T-102'));
      final stoppedState = await _until(
        detail,
        (s) => s.ticket?.isStopped == true,
      );
      expect(stoppedState.ticket?.phase, TicketPhase.personAnswer);
      expect(stoppedState.ticket?.statusReason, 'stopped');
      expect(transport.calls, contains('stop:T-102'));
    });

    test('MainSessionBloc preserves failedDraftText on instruct error and reports fileWarnings', () async {
      final transport = FakeTransport()
        ..instructError = const SuperAgentApiException(500, 'route failed');
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(session, (s) => s.initialLoaded);

      session.add(const MainSessionAskSubmitted(text: 'keep my draft'));
      final failed = await _until(
        session,
        (s) => s.failedDraftNonce == 1 && !s.sending,
      );
      expect(failed.failedDraftText, 'keep my draft');
      expect(failed.routerHistory, isEmpty);
      final errState1 = await _until(conn, (s) => s.errorMessage != null);
      expect(errState1.errorMessage, contains('route failed'));

      transport.instructError = null;
      transport.nextFileWarnings = const ['未找到文件 missing.dart'];
      session.add(
        const MainSessionAskSubmitted(text: 'check @file:missing.dart'),
      );
      final warned = await _until(
        session,
        (s) => s.lastFileWarnings.isNotEmpty && !s.sending,
      );
      expect(warned.lastFileWarnings, ['未找到文件 missing.dart']);
      final errState2 = await _until(
        conn,
        (s) => s.errorMessage?.contains('missing.dart') == true,
      );
      expect(errState2.errorMessage, contains('未找到文件 missing.dart'));
    });

    test('MainSessionBloc failedDraftNonce stays monotonic across disconnect/reconnect reset', () async {
      final transport = FakeTransport()
        ..instructError = const SuperAgentApiException(500, 'route failed');
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      final controller = WorkbenchComposerController();
      addTearDown(() {
        controller.dispose();
        unawaited(session.close());
        unawaited(detail.close());
        unawaited(board.close());
        unawaited(conn.close());
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(session, (s) => s.initialLoaded);

      // 1. First failure consumes nonce 1 on the persistent shell controller.
      session.add(const MainSessionAskSubmitted(text: 'first failed draft'));
      final firstFailed = await _until(
        session,
        (s) => s.failedDraftNonce == 1 && !s.sending,
      );
      controller.markFailedDraftConsumed(
        'router',
        firstFailed.failedDraftNonce,
      );
      expect(controller.hasConsumedFailedDraft('router', 1), isTrue);

      // 2. Disconnect triggers _MainSessionReset, then reconnect.
      conn.add(const ConnectionDisconnected());
      await _until(session, (s) => !s.initialLoaded && s.failedDraftNonce == 0);
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(session, (s) => s.initialLoaded);

      // 3. Another failed send after reconnect emits nonce 2 (> 1) so the
      //    persistent composer controller does not silently drop the draft.
      session.add(const MainSessionAskSubmitted(text: 'second failed draft'));
      final secondFailed = await _until(
        session,
        (s) => s.failedDraftNonce > 0 && !s.sending,
      );
      expect(
        secondFailed.failedDraftNonce,
        greaterThan(firstFailed.failedDraftNonce),
      );
      expect(secondFailed.failedDraftText, 'second failed draft');
      expect(
        controller.hasConsumedFailedDraft(
          'router',
          secondFailed.failedDraftNonce,
        ),
        isFalse,
      );
    });

    test('GovernanceBloc and InsightsBloc preserve form state on failure and support 409 force-delete role', () async {
      final transport =
          FakeTransport(
              initialProjects: const [
                ProjectView(
                  name: 'app',
                  kind: 'local',
                  path: '/tmp/app',
                  ownerRole: 'coder',
                ),
              ],
            )
            ..saveRoleError = const SuperAgentApiException(400, 'invalid model')
            ..addDecisionError = const SuperAgentApiException(
              400,
              'bad decision',
            )
            ..activeTicketsByRole = {
              'coder': ['T-101', 'T-102'],
            };

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final gov = GovernanceBloc(connection: conn);
      final insights = InsightsBloc(connection: conn);
      addTearDown(() async {
        await insights.close();
        await gov.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      insights.add(const InsightsDecisionsStageActivated());
      await _until(gov, (s) => !s.isLoading && s.roles.isNotEmpty);
      await _until(insights, (s) => !s.isLoading && s.decisionLog.isNotEmpty);

      gov.add(GovernanceRoleSaved(role: transport.currentRoles.first));
      final govFailed = await _until(
        gov,
        (s) => !s.isSaving && s.saveError != null,
      );
      expect(govFailed.saveSuccessNonce, 0);
      expect(govFailed.saveError, contains('invalid model'));

      insights.add(
        const InsightsDecisionAdded(
          kind: 'decided',
          topic: 'topic',
          quote: 'quote',
        ),
      );
      final insFailed = await _until(
        insights,
        (s) => !s.isSaving && s.saveError != null,
      );
      expect(insFailed.saveSuccessNonce, 0);
      expect(insFailed.saveError, contains('bad decision'));

      gov.add(const GovernanceRoleDeleted('coder'));
      final conflict = await _until(
        gov,
        (s) => s.pendingForceDeleteRole != null,
      );
      expect(conflict.pendingForceDeleteRole?.roleName, 'coder');
      expect(conflict.pendingForceDeleteRole?.activeTickets, [
        'T-101',
        'T-102',
      ]);

      gov.add(const GovernanceRoleDeleted('coder', force: true));
      final forced = await _until(
        gov,
        (s) => !s.roles.any((r) => r.name == 'coder'),
      );
      expect(forced.pendingForceDeleteRole, isNull);
      expect(forced.lastClearedProjectOwners, ['app']);
      expect(forced.projects.single.ownerRole, isNull);
    });

    test('Phase 5: ConnectionBloc URL normalization, GovernanceBloc modelCatalog, InsightsBloc decision update/delete & health retry/dismiss', () async {
      final requestedUrls = <String>[];
      final transport =
          FakeTransport(
              currentStatus: const HubStatus(
                code: 0,
                items: [
                  HubStatusItem(
                    id: 77,
                    kind: 'effect_gave_up',
                    title: 'GitHub 回写失败',
                  ),
                ],
              ),
            )
            ..currentModelCatalog = const ModelCatalogView(
              defaultProvider: 'anthropic',
              defaultModelId: 'claude-sonnet-4-5',
              providers: [
                ModelCatalogProviderView(
                  id: 'anthropic',
                  models: [
                    ModelCatalogEntryView(id: 'claude-sonnet-4-5'),
                    ModelCatalogEntryView(id: 'claude-opus-4'),
                  ],
                ),
              ],
            );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) {
          requestedUrls.add(baseUrl);
          return transport;
        },
      );
      final gov = GovernanceBloc(connection: conn);
      final insights = InsightsBloc(connection: conn);
      addTearDown(() async {
        await insights.close();
        await gov.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: '127.0.0.1:7788/',
          token: 'tok-alice',
        ),
      );
      final connected = await _until(conn, (s) => s.isConnected);
      expect(connected.hubUrl, 'http://127.0.0.1:7788');
      expect(requestedUrls, ['http://127.0.0.1:7788']);

      final loadedGov = await _until(gov, (s) => s.modelCatalog != null);
      expect(loadedGov.modelCatalog?.defaultProvider, 'anthropic');
      expect(loadedGov.modelCatalog?.modelIdsForProvider('anthropic'), [
        'claude-sonnet-4-5',
        'claude-opus-4',
      ]);

      insights.add(const InsightsDecisionsStageActivated());
      await _until(insights, (s) => s.decisionLog.isNotEmpty);
      insights.add(
        const InsightsDecisionUpdated(
          id: 1,
          kind: 'wont_do',
          topic: 'GUI 框架（更新）',
          quote: '只维护 Flutter 客户端',
          scope: 'acme/gui',
        ),
      );
      final updated = await _until(
        insights,
        (s) => s.decisionLog.any((e) => e.topic == 'GUI 框架（更新）'),
      );
      expect(updated.decisionLog.first.kind, 'wont_do');
      expect(updated.decisionLog.first.scope, 'acme/gui');
      expect(transport.calls, contains('decision-log/update:1'));

      insights.add(const InsightsDecisionDeleted(1));
      final afterDelete = await _until(insights, (s) => s.decisionLog.isEmpty);
      expect(afterDelete.decisionLog, isEmpty);
      expect(transport.calls, contains('decision-log/delete:1'));

      insights.add(const InsightsHealthItemRetried(kind: 'effect', id: 77));
      final afterRetry = await _until(
        conn,
        (s) => s.hubStatus?.items.isEmpty == true,
      );
      expect(afterRetry.hubStatus?.items, isEmpty);
      expect(transport.calls, contains('health/retry:effect:77'));

      transport.currentStatus = const HubStatus(
        code: 0,
        items: [HubStatusItem(id: 88, kind: 'outbox_gave_up', title: '投递超时')],
      );
      conn.add(const ConnectionRefreshed());
      await _until(conn, (s) => s.hubStatus?.items.length == 1);

      insights.add(const InsightsHealthItemDismissed(kind: 'outbox', id: 88));
      await _until(conn, (s) => s.hubStatus?.items.isEmpty == true);
      expect(transport.calls, contains('health/dismiss:outbox:88'));
    });

    test('Eta Phase 1: GovernanceBloc loads defaultRole, TicketDetailBloc loads run analysis and retries failed ticket', () async {
      final transport = FakeTransport(
        initialTickets: [
          const TicketSummary(
            id: 'T-fail',
            shortName: 't-fail',
            title: 'Broken job',
            role: 'coder',
            phase: TicketPhase.personFailed,
            statusDetail: 'model_unavailable',
            canRetry: true,
          ),
        ],
      )..currentDefaultRole = 'coder';
      transport.runArchives['A-1'] = const TraceEntryView(
        seq: 2,
        at: 2000,
        kind: 'assignment.ended',
        assignmentId: 'A-1',
        data: {'durationMs': 4200},
        analysis: RunAnalysisView(
          timingBreakdown: RunTimingBreakdown(
            generationMs: 2500,
            readSearchMs: 500,
            commandMs: 800,
            toolMs: 400,
            totalMs: 4200,
          ),
          effects: [
            RunEffectEntry(kind: 'fs.read', target: 'src/app.ts', count: 1),
            RunEffectEntry(
              kind: 'shell',
              target: 'npm test',
              failed: true,
              count: 1,
            ),
          ],
          steps: [
            RunStepEntry(index: 1, kind: 'thinking', label: '思考推理'),
            RunStepEntry(index: 2, kind: 'tool', label: 'Read src/app.ts'),
          ],
          stepCount: 2,
        ),
      );

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final gov = GovernanceBloc(connection: conn);
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      addTearDown(() async {
        await detail.close();
        await board.close();
        await gov.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:8787',
          token: 'tok',
        ),
      );
      await _until(gov, (s) => s.roles.isNotEmpty && !s.isLoading);
      expect(gov.state.defaultRole, 'coder');

      detail.add(const TicketExecutionVisibilityChanged(true));
      detail.add(const TicketDiagnosticsVisibilityChanged(true));
      detail.add(const TicketPanelOpened('T-fail'));
      await _until(
        detail,
        (s) => !s.isLoading && s.runDetails.containsKey('A-1'),
      );
      expect(detail.state.runDetails['A-1']?.analysis?.stepCount, 2);
      expect(detail.state.runDetails['A-1']?.analysis?.effects.length, 2);

      detail.add(const TicketRetryRequested(ticketId: 'T-fail'));
      await _until(
        detail,
        (s) => !s.retrying && s.ticket?.phase == TicketPhase.working,
      );
      expect(transport.calls, contains('retry:T-fail'));
      expect(transport.retryRequests.last, (
        ticketId: 'T-fail',
        fresh: false,
        profile: null,
      ));

      detail.add(
        const TicketRetryRequested(
          ticketId: 'T-fail',
          fresh: true,
          profile: 'codex-alt',
        ),
      );
      await _until(
        detail,
        (s) => !s.retrying && transport.retryRequests.length >= 2,
      );
      expect(transport.retryRequests.last, (
        ticketId: 'T-fail',
        fresh: true,
        profile: 'codex-alt',
      ));
    });
  });
  group('RightDockCubit', () {
    ConnectionBloc buildConn(FakeTransport transport) => ConnectionBloc(
      clientFactory: ({required baseUrl, required token}) => transport,
    );

    test(
      'opens, selects, renames and closes on-demand tabs including context',
      () async {
        final conn = buildConn(FakeTransport());
        final closed = <String>[];
        final cubit = RightDockCubit(
          connection: conn,
          onTabClosed: (tab) => closed.add(tab.id),
        );
        addTearDown(() async {
          await cubit.close();
          await conn.close();
        });

        // Unified dock starts empty (launcher menu shown).
        expect(cubit.state.tabs, isEmpty);
        expect(cubit.state.activeTabId, isEmpty);
        expect(cubit.state.activeTab, isNull);

        final files = cubit.openFilesTab(
          rootPath: '/work/alpha',
          projectName: 'alpha',
        );
        expect(files, isNotNull);
        expect(cubit.state.activeTabId, files!.id);

        final term = cubit.openTerminalTab(cwd: '/work/alpha');
        expect(term, isNotNull);
        expect(cubit.state.activeTabId, term!.id);
        expect(term.ordinal, 1);

        // On-demand context tab can be opened and closed.
        cubit.selectContext();
        expect(cubit.state.activeTabId, RightPanelTab.contextId);
        expect(cubit.state.tabs.length, 3);
        cubit.selectTab(files.id);
        expect(cubit.state.activeTabId, files.id);

        // Rename terminal.
        cubit.renameTab(term.id, 'dev-server');
        expect(cubit.state.tabById(term.id)!.customTitle, 'dev-server');
        cubit.renameTab(term.id, '   ');
        expect(cubit.state.tabById(term.id)!.customTitle, isNull);

        // Closing the active tab falls back to a neighbor, then empty.
        cubit.selectTab(term.id);
        cubit.closeTab(term.id);
        expect(cubit.state.tabById(term.id), isNull);
        expect(cubit.state.activeTabId, isNot(term.id));
        expect(closed, contains(term.id));
        cubit.closeTab(files.id);
        expect(cubit.state.tabs.length, 1);
        expect(cubit.state.activeTabId, RightPanelTab.contextId);
        cubit.closeTab(RightPanelTab.contextId);
        expect(cubit.state.tabs, isEmpty);
        expect(cubit.state.activeTabId, isEmpty);
      },
    );

    test('caps: max 8 dynamic tabs, max 4 terminal tabs', () async {
      final conn = buildConn(FakeTransport());
      final cubit = RightDockCubit(connection: conn);
      addTearDown(() async {
        await cubit.close();
        await conn.close();
      });

      for (var i = 0; i < 4; i++) {
        expect(cubit.openTerminalTab(cwd: '/tmp/$i'), isNotNull);
      }
      expect(cubit.state.terminalTabCount, 4);
      expect(cubit.state.canAddTerminalTab, isFalse);
      expect(cubit.openTerminalTab(cwd: '/tmp/x'), isNull);

      // Files tabs still allowed up to 8 dynamic.
      for (var i = 0; i < 4; i++) {
        expect(cubit.openFilesTab(rootPath: '/tmp/f$i'), isNotNull);
      }
      expect(cubit.state.dynamicTabCount, 8);
      expect(cubit.state.canAddFilesTab, isFalse);
      expect(cubit.openFilesTab(rootPath: '/tmp/fz'), isNull);

      // Closing one terminal re-opens the terminal cap.
      final termId = cubit.state.tabs
          .firstWhere((t) => t.kind == RightPanelTabKind.terminal)
          .id;
      cubit.closeTab(termId);
      expect(cubit.state.terminalTabCount, 3);
    });

    test(
      'disconnect resets dynamic tabs and fires onReset with closed tabs',
      () async {
        final transport = FakeTransport();
        final conn = buildConn(transport);
        final resetBatches = <List<RightPanelTab>>[];
        final closed = <String>[];
        final cubit = RightDockCubit(
          connection: conn,
          onReset: resetBatches.add,
          onTabClosed: (tab) => closed.add(tab.id),
        );
        addTearDown(() async {
          await cubit.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok',
          ),
        );
        await _until(conn, (s) => s.isConnected);

        cubit.openFilesTab(rootPath: '/work/alpha');
        cubit.openTerminalTab(cwd: '/work/alpha');
        expect(cubit.state.tabs.length, 2);

        conn.add(const ConnectionDisconnected());
        await _until(cubit, (s) => s.tabs.isEmpty);

        expect(cubit.state.tabs, isEmpty);
        expect(cubit.state.activeTabId, isEmpty);
        expect(resetBatches, hasLength(1));
        expect(resetBatches.single, hasLength(2));
        expect(closed, hasLength(2));
      },
    );

    test('TicketDetailBloc serves cached snapshot immediately on ticket re-entry without empty loading flash and clears cache on disconnect', () async {
      final reopenGate = Completer<void>();
      var t101Loads = 0;
      final transport = _ReentryGatedTransport(
        onT101Messages: () async {
          t101Loads++;
          if (t101Loads >= 2) {
            await reopenGate.future;
          }
        },
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        if (!reopenGate.isCompleted) reopenGate.complete();
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(board, (s) => s.tickets.isNotEmpty);

      // First open of T-101 populates snapshot cache.
      detail.add(const TicketPanelOpened('T-101'));
      final loaded101 = await _until(
        detail,
        (s) => s.openTicketId == 'T-101' && !s.isLoading && s.inputs.isNotEmpty,
      );
      expect(loaded101.messages, isNotEmpty);

      // Switch to T-102.
      detail.add(const TicketPanelOpened('T-102'));
      await _until(detail, (s) => s.openTicketId == 'T-102' && !s.isLoading);

      // Switch back to T-101 while background reload is gated: cached data must
      // appear immediately with isLoading == false (zero empty loading frame).
      detail.add(const TicketPanelOpened('T-101'));
      final immediate = await _until(detail, (s) => s.openTicketId == 'T-101');
      expect(immediate.isLoading, isFalse);
      expect(immediate.inputs, isNotEmpty);
      expect(immediate.messages, isNotEmpty);

      reopenGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Disconnecting clears snapshot cache.
      conn.add(const ConnectionDisconnected());
      await _until(detail, (s) => s.openTicketId == null);
    });

    test('TicketDetailBloc merges incremental run streams, honors reset/restricted, and auto-loads live run archives', () async {
      final fake = FakeTransport();
      fake.currentTickets = const [
        TicketSummary(
          id: 'T-live',
          shortName: 't-live',
          title: 'Live worker run',
          phase: TicketPhase.working,
        ),
      ];
      fake.ticketTraces['T-live'] = const [
        TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'assignment.started',
          assignmentId: 'A-live',
          data: {'assignmentId': 'A-live', 'archive': '/tmp/live'},
        ),
      ];
      fake.runArchives['A-live'] = const TraceEntryView(
        seq: 1,
        at: 1000,
        kind: 'assignment.started',
        running: true,
        files: ['stream.jsonl'],
        analysis: RunAnalysisView(
          timingBreakdown: RunTimingBreakdown(
            generationMs: 400,
            readSearchMs: 100,
            commandMs: 200,
            toolMs: 0,
            totalMs: 700,
          ),
          effects: [
            RunEffectEntry(kind: 'shell', target: 'npm test', count: 1),
          ],
          steps: [RunStepEntry(index: 1, kind: 'shell', label: 'npm test')],
          stepCount: 1,
        ),
      );
      fake.onRunStream = (assignmentId, offset, stderrOffset) {
        if (assignmentId == 'A-secret') {
          return const RunStreamChunk(
            assignmentId: 'A-secret',
            running: true,
            restricted: true,
            restrictionReason: 'secret_data_class',
          );
        }
        if (offset == 0) {
          return const RunStreamChunk(
            assignmentId: 'A-live',
            running: true,
            events: [
              RunStreamLine(
                seq: 1,
                kind: 'assistant',
                summary: 'first chunk',
                raw: '{"line":1}',
              ),
            ],
            stderr: 'err1\n',
            nextOffset: 10,
            nextStderrOffset: 5,
            totalBytes: 20,
            totalStderrBytes: 5,
            hasMore: true,
          );
        }
        return const RunStreamChunk(
          assignmentId: 'A-live',
          running: false,
          events: [
            RunStreamLine(
              seq: 2,
              kind: 'tool_result',
              summary: 'second chunk',
              raw: '{"line":2}',
            ),
          ],
          stderr: 'err2\n',
          nextOffset: 20,
          nextStderrOffset: 10,
          totalBytes: 20,
          totalStderrBytes: 10,
          hasMore: false,
        );
      };

      final conn = buildConn(fake);
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      addTearDown(() async {
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok',
        ),
      );
      await _until(conn, (s) => s.isConnected);
      await board.refresh();

      // Opening a running ticket with Diagnostics visible auto-loads run archive for assignment.started.
      detail.add(const TicketExecutionVisibilityChanged(true));
      detail.add(const TicketDiagnosticsVisibilityChanged(true));
      detail.add(const TicketPanelOpened('T-live'));
      await _until(detail, (s) => s.runDetails.containsKey('A-live'));
      expect(detail.state.runDetails['A-live']?.running, isTrue);

      // Incremental pull appends lines and advances offsets.
      detail.add(const TicketRunStreamRequested('A-live', reset: true));
      await _until(
        detail,
        (s) => (s.runStreams['A-live']?.events.length ?? 0) == 1,
      );
      expect(detail.state.runStreams['A-live']?.nextOffset, 10);
      expect(detail.state.runStreams['A-live']?.stderr, 'err1\n');

      detail.add(const TicketRunStreamRequested('A-live'));
      await _until(
        detail,
        (s) => (s.runStreams['A-live']?.events.length ?? 0) == 2,
      );
      expect(detail.state.runStreams['A-live']?.nextOffset, 20);
      expect(detail.state.runStreams['A-live']?.stderr, 'err1\nerr2\n');
      expect(detail.state.runStreams['A-live']?.running, isFalse);

      // reset: true restarts from offset 0.
      detail.add(const TicketRunStreamRequested('A-live', reset: true));
      await _until(
        detail,
        (s) => (s.runStreams['A-live']?.events.length ?? 0) == 1,
      );

      // Secret data class sets restricted flag cleanly.
      detail.add(const TicketRunStreamRequested('A-secret', reset: true));
      await _until(detail, (s) => s.runStreams['A-secret']?.restricted == true);
      expect(
        detail.state.runStreams['A-secret']?.restrictionReason,
        'secret_data_class',
      );
    });

    test(
      'GovernanceBloc loads and manages integrations, tests, and watches',
      () async {
        final fake = FakeTransport();
        fake.currentIntegrations = [
          const IntegrationView(
            id: 'gitlab-mock',
            kind: 'mcp',
            name: 'GitLab Mock',
            enabled: true,
            settings: {'transport': 'stdio', 'accessMode': 'read_only'},
          ),
        ];
        fake.currentWatches = [
          const ExternalWatchView(
            id: 'wch_1',
            ownerKind: 'plan',
            ownerId: '15',
            integrationId: 'gitlab-mock',
            mode: 'mcp_poll',
            label: 'MR908 merged',
          ),
        ];

        final conn = buildConn(fake);
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() async {
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok',
          ),
        );
        await _until(gov, (s) => s.hasLoaded);
        gov.add(
          const GovernanceSlicesActivated({
            GovernanceSlice.integrations,
            GovernanceSlice.watches,
          }),
        );
        await _until(gov, (s) => s.integrations.length == 1);
        expect(gov.state.integrations.single.id, 'gitlab-mock');
        expect(gov.state.watches.single.id, 'wch_1');

        gov.add(
          const GovernanceIntegrationSaved(
            integration: IntegrationView(
              id: 'gl-hook',
              kind: 'plugin',
              name: 'GitLab Hook',
              enabled: true,
              settings: {'command': 'node'},
            ),
          ),
        );
        await _until(gov, (s) => s.integrations.length == 2);

        gov.add(const GovernanceIntegrationTested(id: 'gitlab-mock'));
        await _until(gov, (s) => s.lastIntegrationTestResult != null);
        expect(gov.state.lastIntegrationTestResult?.ok, isTrue);

        gov.add(const GovernanceWatchCancelled(id: 'wch_1', kind: 'watch'));
        await _until(gov, (s) => s.watches.isEmpty);

        gov.add(const GovernanceIntegrationDeleted('gl-hook'));
        await _until(gov, (s) => s.integrations.length == 1);
      },
    );
  });

  group('TicketBoardCubit archive on demand & coalescing', () {
    test('defaults to includeArchived: false on refresh and push, and loads archived on demand for is:archived search and board archive view', () async {
      final transport = FakeTransport(
        initialTickets: const [
          TicketSummary(
            id: 'T-ACT-1',
            shortName: 't-act-1',
            title: 'Active work',
            phase: TicketPhase.working,
          ),
          TicketSummary(
            id: 'T-ARC-1',
            shortName: 't-arc-1',
            title: 'Archived history',
            phase: TicketPhase.archived,
          ),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      addTearDown(() async {
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.isConnected);

      // 1. Default refresh excludes archived tickets.
      await board.refresh();
      expect(transport.ticketQueryLog.last.includeArchived, isFalse);
      expect(board.state.tickets.map((t) => t.id).toList(), ['T-ACT-1']);
      expect(board.archivedLoaded, isFalse);

      // 2. Push hub.changed refresh also stays at includeArchived: false.
      transport.emitHubChange('ticket', ticketId: 'T-ACT-1');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transport.ticketQueryLog.last.includeArchived, isFalse);
      expect(board.state.tickets.map((t) => t.id).toList(), ['T-ACT-1']);

      // 3. Enabling archived search triggers on-demand includeArchived: true fetch.
      board.searchChanged('is:archived');
      await _until(board, (s) => s.summaryById('T-ARC-1') != null);
      expect(transport.ticketQueryLog.last.includeArchived, isTrue);
      expect(board.archivedLoaded, isTrue);

      // 4. Clearing search and refreshing returns to includeArchived: false.
      board.searchChanged('');
      await board.refresh();
      expect(transport.ticketQueryLog.last.includeArchived, isFalse);
      expect(board.state.tickets.map((t) => t.id).toList(), ['T-ACT-1']);
      expect(board.archivedLoaded, isFalse);

      // 5. Opening board archive view triggers on-demand includeArchived: true fetch.
      board.setArchiveViewActive(true);
      await _until(board, (s) => s.summaryById('T-ARC-1') != null);
      expect(transport.ticketQueryLog.last.includeArchived, isTrue);
      expect(board.archivedLoaded, isTrue);

      // 6. Leaving board archive view returns subsequent refreshes to includeArchived: false.
      board.setArchiveViewActive(false);
      await board.refresh();
      expect(transport.ticketQueryLog.last.includeArchived, isFalse);
      expect(board.state.tickets.map((t) => t.id).toList(), ['T-ACT-1']);
    });

    test('coalesces concurrent refreshes so an includeArchived: true request is never downgraded to false', () async {
      final firstGate = Completer<void>();
      final transport = _GatedTicketsTransport(
        firstGate: firstGate,
        initialTickets: const [
          TicketSummary(
            id: 'T-ACT-1',
            shortName: 't-act-1',
            title: 'Active work',
            phase: TicketPhase.working,
          ),
          TicketSummary(
            id: 'T-ARC-1',
            shortName: 't-arc-1',
            title: 'Archived history',
            phase: TicketPhase.archived,
          ),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      addTearDown(() async {
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.isConnected);

      // Start default includeArchived: false refresh (blocked on firstGate).
      final f1 = board.refresh();
      // Queue an includeArchived: true refresh, followed by an includeArchived: false refresh.
      final f2 = board.refresh(null, true);
      final f3 = board.refresh(null, false);

      firstGate.complete();
      await Future.wait([f1, f2, f3]);

      // Exactly 2 network calls: initial false + coalesced trailing true (never downgraded).
      expect(transport.ticketQueryLog.map((e) => e.includeArchived).toList(), [
        false,
        true,
      ]);
      expect(board.state.tickets.map((t) => t.id).toList(), [
        'T-ACT-1',
        'T-ARC-1',
      ]);
      expect(board.archivedLoaded, isTrue);
    });

    test('opening an archived ticket outside Kanban/List hydrates summary and archiving an open ticket survives post-archive push refresh', () async {
      final transport = FakeTransport(
        initialTickets: const [
          TicketSummary(
            id: 'T-ACT-1',
            shortName: 't-act-1',
            title: 'Active work',
            phase: TicketPhase.ended,
          ),
          TicketSummary(
            id: 'T-ARC-1',
            shortName: 't-arc-1',
            title: 'Archived history',
            phase: TicketPhase.archived,
          ),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      addTearDown(() async {
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.isConnected);
      await board.refresh();
      expect(board.shouldIncludeArchived, isFalse);
      expect(board.state.summaryById('T-ARC-1'), isNull);

      // 1. Opening an archived ticket when board does not have it hydrates via ticketIds.
      detail.add(const TicketPanelOpened('T-ARC-1'));
      final openedArchived = await _until(
        detail,
        (s) => s.openTicketId == 'T-ARC-1' && !s.isLoading,
      );
      expect(openedArchived.ticket?.id, 'T-ARC-1');
      expect(openedArchived.ticket?.phase, TicketPhase.archived);
      expect(
        transport.ticketQueryLog.any(
          (q) => q.ticketIds?.contains('T-ARC-1') == true,
        ),
        isTrue,
      );

      // Subsequent includeArchived: false push refresh preserves the pinned open archived ticket.
      transport.emitHubChange('ticket', ticketId: 'T-ACT-1');
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(board.state.summaryById('T-ARC-1')?.phase, TicketPhase.archived);
      expect(detail.state.ticket?.id, 'T-ARC-1');

      // 2. Open active ticket T-ACT-1, archive it while shouldIncludeArchived == false,
      // and verify post-archive hub.changed push refresh does not evict it.
      detail.add(const TicketPanelOpened('T-ACT-1'));
      await _until(detail, (s) => s.openTicketId == 'T-ACT-1' && !s.isLoading);

      detail.add(const TicketArchiveRequested(ticketId: 'T-ACT-1'));
      await _until(
        detail,
        (s) =>
            s.lastActionOutcome?.kind == TicketActionKind.archive &&
            s.lastActionOutcome?.succeeded == true,
      );
      expect(detail.state.ticket?.id, 'T-ACT-1');
      expect(detail.state.ticket?.phase, TicketPhase.archived);

      // Simulate hub.changed WS event arriving after archive with shouldIncludeArchived == false.
      transport.emitHubChange('ticket', ticketId: 'T-ACT-1');
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(board.state.summaryById('T-ACT-1')?.phase, TicketPhase.archived);
      expect(detail.state.ticket?.id, 'T-ACT-1');
      expect(detail.state.ticket?.phase, TicketPhase.archived);
    });

    test('MainSessionBloc poll replaceTickets resets _archivedLoaded so returning to Kanban or searching is:archived refetches', () async {
      final transport = FakeTransport(
        initialTickets: const [
          TicketSummary(
            id: 'T-ACT-1',
            shortName: 't-act-1',
            title: 'Active work',
            phase: TicketPhase.working,
          ),
          TicketSummary(
            id: 'T-ARC-1',
            shortName: 't-arc-1',
            title: 'Archived history',
            phase: TicketPhase.archived,
          ),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(session, (s) => s.initialLoaded);

      // Visit Kanban -> loads archived tickets.
      board.setArchiveViewActive(true);
      await _until(board, (s) => s.summaryById('T-ARC-1') != null);
      expect(board.archivedLoaded, isTrue);

      // Leave Kanban for Main Session -> archive view inactive.
      board.setArchiveViewActive(false);

      // Advance main-session conversation and run a poll -> fetches includeArchived: false
      // and replaces board tickets, which must reset archivedLoaded to false.
      transport.currentConversation.add(
        const ConversationItemView(
          id: 99,
          speaker: 'router',
          author: 'router',
          text: 'new router reply',
          at: 5000,
        ),
      );
      final pollDone = Completer<void>();
      session.add(MainSessionPolled(pollDone));
      await pollDone.future;

      expect(board.state.summaryById('T-ARC-1'), isNull);
      expect(board.archivedLoaded, isFalse);

      // Returning to Kanban must refetch with includeArchived: true.
      board.setArchiveViewActive(true);
      await _until(board, (s) => s.summaryById('T-ARC-1') != null);
      expect(board.archivedLoaded, isTrue);
      expect(transport.ticketQueryLog.last.includeArchived, isTrue);
    });

    test('coalesced refresh preserves explicit refresh across onSync, never downgrades in-flight true, isolates push errors, and scopes archive view owners', () async {
      final firstGate = Completer<void>();
      final transport = _ProgrammableTicketsTransport(
        initialTickets: const [
          TicketSummary(
            id: 'T-ACT-1',
            shortName: 't-act-1',
            title: 'Active work',
            phase: TicketPhase.working,
          ),
          TicketSummary(
            id: 'T-ARC-1',
            shortName: 't-arc-1',
            title: 'Archived history',
            phase: TicketPhase.archived,
          ),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      addTearDown(() async {
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.isConnected);

      // 1. In-flight refresh(null, true) + queued refresh(null, false) + mid-flight onSync:
      // must NOT drop explicit result on onSync and must NOT downgrade wave 2 to false.
      transport.nextGates.add(firstGate);
      final explicitTrue = board.refresh(null, true);
      final queuedFalse = board.refresh(null, false);
      // Bump _syncEpoch mid-flight via non-fresh ConnectionRefreshed.
      conn.add(const ConnectionRefreshed());
      await Future<void>.delayed(const Duration(milliseconds: 10));

      firstGate.complete();
      final results = await Future.wait([explicitTrue, queuedFalse]);
      expect(results[0].any((t) => t.id == 'T-ARC-1'), isTrue);
      expect(results[1].any((t) => t.id == 'T-ARC-1'), isTrue);
      expect(board.state.summaryById('T-ARC-1'), isNotNull);
      expect(transport.ticketQueryLog.every((q) => q.includeArchived), isTrue);

      // 2. Best-effort push error on wave 2 must NOT leak to explicit wave 1 caller.
      final wave1Gate = Completer<void>();
      transport.nextGates.add(wave1Gate);
      transport.failCallIndices.add(transport.callCount + 1);
      final explicitOk = board.refresh(null, false);
      transport.emitHubChange('ticket', ticketId: 'T-ACT-1');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      wave1Gate.complete();
      final okResult = await explicitOk;
      expect(okResult.map((t) => t.id), contains('T-ACT-1'));

      // 3. Owner-scoped setArchiveViewActive: outgoing owner dispose does not clobber incoming.
      final outgoingOwner = Object();
      final incomingOwner = Object();
      board.setArchiveViewActive(true, owner: outgoingOwner);
      board.setArchiveViewActive(true, owner: incomingOwner);
      board.setArchiveViewActive(false, owner: outgoingOwner);
      expect(board.shouldIncludeArchived, isTrue);
      board.setArchiveViewActive(false, owner: incomingOwner);
      expect(board.shouldIncludeArchived, isFalse);
    });

    test('searchChanged uses ensureArchivedLoaded without queueing extra waves per keystroke and onReset clears _batchIncludeArchived', () async {
      final transport = _ProgrammableTicketsTransport(
        initialTickets: const [
          TicketSummary(
            id: 'T-ACT-1',
            shortName: 't-act-1',
            title: 'Active work',
            phase: TicketPhase.working,
          ),
          TicketSummary(
            id: 'T-ARC-1',
            shortName: 't-arc-1',
            title: 'Archived alpha',
            phase: TicketPhase.archived,
          ),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      addTearDown(() async {
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.isConnected);

      // 1. Typing multiple characters in an archived search while wave 1 is in
      // flight must NOT queue extra waves per keystroke.
      final searchGate = Completer<void>();
      transport.nextGates.add(searchGate);
      board.searchChanged('is:archived a');
      board.searchChanged('is:archived al');
      board.searchChanged('is:archived alp');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      searchGate.complete();
      await _until(board, (s) => s.summaryById('T-ARC-1') != null);
      expect(transport.ticketQueryLog, hasLength(1));
      expect(transport.ticketQueryLog.single.includeArchived, isTrue);

      // Clear archived search so shouldIncludeArchived returns to false.
      board.searchChanged('');
      expect(board.shouldIncludeArchived, isFalse);

      // 2. An in-flight old-session refresh(null, true) interrupted by
      // disconnect/onReset + reconnect + refresh(null, false) must NOT inherit
      // _batchIncludeArchived == true on the post-reconnect fetch.
      final oldSessionGate = Completer<void>();
      transport.nextGates.add(oldSessionGate);
      final oldRefresh = board.refresh(null, true);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      conn.add(const ConnectionDisconnected());
      await _until(conn, (s) => !s.isConnected);
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.isConnected);

      final queryCountBeforeNewRefresh = transport.ticketQueryLog.length;
      final newRefresh = board.refresh(null, false);
      oldSessionGate.complete();
      await Future.wait([oldRefresh, newRefresh]);

      final postReconnectQueries = transport.ticketQueryLog.sublist(
        queryCountBeforeNewRefresh,
      );
      expect(postReconnectQueries, isNotEmpty);
      expect(postReconnectQueries.last.includeArchived, isFalse);
      expect(board.archivedLoaded, isFalse);
    });
  });
}

class _GatedMessagesTransport extends FakeTransport {
  final String ticketId;
  final Future<void> gate;

  _GatedMessagesTransport({required this.ticketId, required this.gate});

  @override
  Future<TicketConversation> messages(String id) async {
    if (id == ticketId) {
      await gate;
    }
    return super.messages(id);
  }
}

class _DelayedEvalFailTransport extends FakeTransport {
  final bool Function() shouldFail;
  final void Function() onUpdates;

  _DelayedEvalFailTransport({
    required this.shouldFail,
    required this.onUpdates,
  });

  @override
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
  }) async {
    return AskResult(
      disposition: 'queued',
      triggerId: 'gui:instruct:$requestId',
    );
  }

  @override
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  }) async {
    onUpdates();
    if (ref.startsWith('gui:instruct:')) {
      if (shouldFail()) {
        return const TicketUpdatesSnapshot(
          outcome: 'eval_failed',
          reason: 'model_error',
          detail: '429 quota exceeded',
          settled: true,
        );
      }
      return const TicketUpdatesSnapshot(
        outcome: 'queued',
        reason: 'awaiting_eval',
        settled: false,
      );
    }
    return super.updates(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      waitMs: waitMs,
      includeInputs: includeInputs,
      includeMessages: includeMessages,
      inputsAfter: inputsAfter,
    );
  }
}

class _HubPersistedEvalFailTransport extends FakeTransport {
  final bool Function() shouldFail;
  bool _emittedFailureBubble = false;

  _HubPersistedEvalFailTransport({required this.shouldFail});

  @override
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
  }) async {
    final triggerId = 'gui:instruct:$requestId';
    currentConversation.add(
      ConversationItemView(
        id: currentConversation.length + 1,
        speaker: 'person',
        author: 'alice',
        triggerId: triggerId,
        text: text,
        at: 2000,
      ),
    );
    return AskResult(disposition: 'queued', triggerId: triggerId);
  }

  @override
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  }) async {
    if (ref.startsWith('gui:instruct:')) {
      if (shouldFail()) {
        if (!_emittedFailureBubble) {
          _emittedFailureBubble = true;
          currentConversation.add(
            ConversationItemView(
              id: currentConversation.length + 1,
              speaker: 'router',
              author: 'router',
              triggerId: ref,
              status: 'failed',
              text: '未能完成任务分派（model_error）：429 quota exceeded',
              at: 2100,
            ),
          );
        }
        return const TicketUpdatesSnapshot(
          outcome: 'eval_failed',
          reason: 'model_error',
          detail: '429 quota exceeded',
          settled: true,
        );
      }
      return const TicketUpdatesSnapshot(
        outcome: 'queued',
        reason: 'awaiting_eval',
        settled: false,
      );
    }
    return super.updates(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      waitMs: waitMs,
      includeInputs: includeInputs,
      includeMessages: includeMessages,
      inputsAfter: inputsAfter,
    );
  }
}

class _HubRouterClarifyTransport extends FakeTransport {
  final bool Function() shouldClarify;
  bool _emittedClarifyBubble = false;

  _HubRouterClarifyTransport({required this.shouldClarify});

  @override
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
  }) async {
    final triggerId = 'gui:instruct:$requestId';
    currentConversation.add(
      ConversationItemView(
        id: currentConversation.length + 1,
        speaker: 'person',
        author: 'alice',
        triggerId: triggerId,
        text: text,
        at: 2000,
      ),
    );
    return AskResult(disposition: 'queued', triggerId: triggerId);
  }

  @override
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  }) async {
    if (ref.startsWith('gui:instruct:')) {
      if (shouldClarify()) {
        if (!_emittedClarifyBubble) {
          _emittedClarifyBubble = true;
          currentConversation.add(
            ConversationItemView(
              id: currentConversation.length + 1,
              speaker: 'router',
              author: 'router',
              triggerId: ref,
              text: '请确认你要 commit 哪张工单：T-ef2ade94 已提交，T-4961ccb3 仍在开发中。',
              at: 2100,
            ),
          );
        }
        return const TicketUpdatesSnapshot(
          outcome: 'ignore',
          reason: 'clarify_target',
          settled: true,
        );
      }
      return const TicketUpdatesSnapshot(
        outcome: 'queued',
        reason: 'awaiting_eval',
        settled: false,
      );
    }
    return super.updates(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      waitMs: waitMs,
      includeInputs: includeInputs,
      includeMessages: includeMessages,
      inputsAfter: inputsAfter,
    );
  }
}

class _ReentryGatedTransport extends FakeTransport {
  final Future<void> Function() onT101Messages;

  _ReentryGatedTransport({required this.onT101Messages});

  @override
  Future<TicketConversation> messages(String ticketId) async {
    if (ticketId == 'T-101') {
      await onT101Messages();
    }
    return super.messages(ticketId);
  }
}

class _GatedTicketsTransport extends FakeTransport {
  final Completer<void> firstGate;
  bool _gatedOnce = false;

  _GatedTicketsTransport({required this.firstGate, super.initialTickets});

  @override
  Future<List<TicketSummary>> tickets({
    bool includeArchived = false,
    List<String>? ticketIds,
  }) async {
    if (!_gatedOnce) {
      _gatedOnce = true;
      await firstGate.future;
    }
    return super.tickets(
      includeArchived: includeArchived,
      ticketIds: ticketIds,
    );
  }
}

class _ProgrammableTicketsTransport extends FakeTransport {
  final List<Completer<void>> nextGates = [];
  final Set<int> failCallIndices = {};
  int callCount = 0;

  _ProgrammableTicketsTransport({super.initialTickets});

  @override
  Future<List<TicketSummary>> tickets({
    bool includeArchived = false,
    List<String>? ticketIds,
  }) async {
    final callIdx = callCount++;
    if (nextGates.isNotEmpty) {
      final gate = nextGates.removeAt(0);
      await gate.future;
    }
    if (failCallIndices.contains(callIdx)) {
      throw const SuperAgentApiException(503, 'transient push failure');
    }
    return super.tickets(
      includeArchived: includeArchived,
      ticketIds: ticketIds,
    );
  }
}
