import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/config/app_defaults.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

/// [FakeTransport] subclass that lets tests inject controlled delays and
/// measure peak concurrency for `status`, `conversation`, `updates`, and
/// `planDetail` calls.
class _DelayedFakeTransport extends FakeTransport {
  Duration statusDelay = Duration.zero;
  Duration conversationDelay = Duration.zero;
  Duration updatesDelay = Duration.zero;
  Duration planDetailDelay = Duration.zero;

  int statusCalls = 0;
  int statusInFlight = 0;
  int maxStatusConcurrent = 0;

  int conversationCalls = 0;
  int conversationInFlight = 0;
  int maxConversationConcurrent = 0;

  int updatesCalls = 0;
  int updatesInFlight = 0;
  int maxUpdatesConcurrent = 0;

  int planDetailCalls = 0;
  int planDetailInFlight = 0;
  int maxPlanDetailConcurrent = 0;

  void resetMetrics() {
    statusCalls = 0;
    statusInFlight = 0;
    maxStatusConcurrent = 0;
    conversationCalls = 0;
    conversationInFlight = 0;
    maxConversationConcurrent = 0;
    updatesCalls = 0;
    updatesInFlight = 0;
    maxUpdatesConcurrent = 0;
    planDetailCalls = 0;
    planDetailInFlight = 0;
    maxPlanDetailConcurrent = 0;
  }

  @override
  Future<HubStatus> status() async {
    statusCalls++;
    statusInFlight++;
    if (statusInFlight > maxStatusConcurrent) {
      maxStatusConcurrent = statusInFlight;
    }
    try {
      if (statusDelay > Duration.zero) {
        await Future<void>.delayed(statusDelay);
      }
      return await super.status();
    } finally {
      statusInFlight--;
    }
  }

  @override
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    String? to,
    int? limit,
    int waitMs = 0,
  }) async {
    conversationCalls++;
    conversationInFlight++;
    if (conversationInFlight > maxConversationConcurrent) {
      maxConversationConcurrent = conversationInFlight;
    }
    try {
      if (conversationDelay > Duration.zero) {
        await Future<void>.delayed(conversationDelay);
      }
      return await super.conversation(
        after: after,
        before: before,
        to: to,
        limit: limit,
        waitMs: waitMs,
      );
    } finally {
      conversationInFlight--;
    }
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
    updatesCalls++;
    updatesInFlight++;
    if (updatesInFlight > maxUpdatesConcurrent) {
      maxUpdatesConcurrent = updatesInFlight;
    }
    try {
      if (updatesDelay > Duration.zero) {
        await Future<void>.delayed(updatesDelay);
      }
      return await super.updates(
        ref: ref,
        after: after,
        activityAfter: activityAfter,
        waitMs: waitMs,
        includeInputs: includeInputs,
        includeMessages: includeMessages,
        inputsAfter: inputsAfter,
      );
    } finally {
      updatesInFlight--;
    }
  }

  @override
  Future<PlanDetailView> planDetail(
    Object planRef, {
    bool includeArtifactBodies = false,
  }) async {
    planDetailCalls++;
    planDetailInFlight++;
    if (planDetailInFlight > maxPlanDetailConcurrent) {
      maxPlanDetailConcurrent = planDetailInFlight;
    }
    try {
      if (planDetailDelay > Duration.zero) {
        await Future<void>.delayed(planDetailDelay);
      }
      return await super.planDetail(
        planRef,
        includeArtifactBodies: includeArtifactBodies,
      );
    } finally {
      planDetailInFlight--;
    }
  }
}

void main() {
  testWidgets(
    'ConnectionBloc drops overlapping health checks while status() is in flight',
    (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final transport = _DelayedFakeTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
        healthCheckInterval: AppDefaults.defaultHealthCheckInterval,
      );
      addTearDown(() => unawaited(conn.close()));

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await tester.pump();
      expect(conn.state.isConnected, isTrue);

      // Simulate a slow 12s status() response (longer than 10s interval).
      transport.resetMetrics();
      transport.statusDelay = const Duration(seconds: 12);

      // First scheduled tick fires at t=10s.
      await tester.pump(const Duration(seconds: 10));
      expect(transport.statusCalls, 1);
      expect(transport.statusInFlight, 1);

      // Manual / duplicate tick while in flight must be dropped.
      conn.add(const ConnectionHealthCheckTicked());
      await tester.pump();
      expect(transport.statusCalls, 1);
      expect(transport.maxStatusConcurrent, 1);

      // Even after another 10s (t=20s), the first probe is still running, so
      // no second probe may overlap.
      await tester.pump(const Duration(seconds: 10));
      expect(transport.statusCalls, 1);
      expect(transport.maxStatusConcurrent, 1);

      // First probe finishes at t=22s; next probe fires 10s later (t=32s).
      await tester.pump(const Duration(seconds: 2));
      expect(transport.statusInFlight, 0);
      await tester.pump(const Duration(seconds: 9));
      expect(transport.statusCalls, 1);
      await tester.pump(const Duration(seconds: 1));
      expect(transport.statusCalls, 2);
      expect(transport.maxStatusConcurrent, 1);

      // Let the 2nd in-flight delayed probe settle before closing.
      await tester.pump(const Duration(seconds: 12));
      unawaited(conn.close());
    },
  );

  testWidgets(
    'ConnectionBloc pauses health checks in background and probes once on resume with WS recovery',
    (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final transport = _DelayedFakeTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
        healthCheckInterval: AppDefaults.defaultHealthCheckInterval,
      );
      addTearDown(() => unawaited(conn.close()));

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await tester.pump();
      expect(conn.state.isConnected, isTrue);
      expect(conn.state.syncGeneration, 1);

      transport.resetMetrics();
      final wsConnectsBefore = transport.wsConnectCount;

      // Background the app: zero health checks should fire for 30 seconds.
      conn.add(const ConnectionLifecycleChanged(isForeground: false));
      await tester.pump();
      expect(conn.state.isForeground, isFalse);
      expect(conn.currentSession.isForeground, isFalse);

      await tester.pump(const Duration(seconds: 30));
      expect(transport.statusCalls, 0);

      // Simulate WebSocket drop while backgrounded, then return to foreground.
      transport.isWebSocketConnected = false;
      await tester.pump();
      conn.add(const ConnectionLifecycleChanged(isForeground: true));
      await tester.pump();

      // Resume triggers immediate health probe -> reconnects WS -> bumps
      // syncGeneration via ConnectionRefreshed.
      expect(conn.state.isForeground, isTrue);
      expect(transport.statusCalls, greaterThanOrEqualTo(1));
      expect(transport.wsConnectCount, greaterThan(wsConnectsBefore));
      expect(conn.state.syncGeneration, 2);

      // Regular 10s health checks resume after foreground catch-up.
      final callsAfterResume = transport.statusCalls;
      await tester.pump(const Duration(seconds: 10));
      expect(transport.statusCalls, callsAfterResume + 1);

      unawaited(conn.close());
    },
  );

  testWidgets(
    'MainSessionBloc, TicketDetailBloc, and PlansBloc adapt to WS state, avoid overlapping 4s slow polls, and pause in background',
    (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final transport = _DelayedFakeTransport();
      transport.currentPlans = const [
        PlanDetailView(
          id: 42,
          slug: 'plan-adaptive',
          title: 'Adaptive Plan',
          summary: 'Testing adaptive polling',
          bodyMarkdown: '# Body',
          status: PlanStatus.executing,
          project: 'demo',
          orchestratorRole: 'Coder',
          sessionActive: true,
          version: 1,
        ),
      ];

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
        healthCheckInterval: null,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(
        connection: conn,
        board: board,
        pollInterval: AppDefaults.defaultPollInterval,
        connectedPollInterval: AppDefaults.defaultConnectedPollInterval,
      );
      final mainSession = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
        pollInterval: AppDefaults.defaultPollInterval,
        connectedPollInterval: AppDefaults.defaultConnectedPollInterval,
      );
      final plans = PlansBloc(
        connection: conn,
        pollInterval: AppDefaults.defaultPollInterval,
        connectedPollInterval: AppDefaults.defaultConnectedPollInterval,
      );
      addTearDown(() {
        unawaited(plans.close());
        unawaited(mainSession.close());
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
      await tester.pump();
      expect(conn.state.isConnected, isTrue);
      expect(conn.currentSession.isWebSocketConnected, isTrue);

      // Open a ticket and select a plan so all three domain pollers actively
      // issue HTTP calls when their timers fire.
      detail.add(const TicketPanelOpened('T-102'));
      plans.add(const PlanSelected(42));
      await tester.pump();

      transport.resetMetrics();

      // 1) WebSocket healthy: no polls fire at 3s, 6s, ... 19s.
      await tester.pump(const Duration(seconds: 19));
      expect(transport.conversationCalls, 0);
      expect(transport.updatesCalls, 0);
      expect(transport.planDetailCalls, 0);

      // At t=20s (connectedPollInterval), one catch-up poll fires for each.
      await tester.pump(const Duration(seconds: 1));
      expect(transport.conversationCalls, 1);
      expect(transport.updatesCalls, 1);
      expect(transport.planDetailCalls, 1);

      // 2) WebSocket drops + 4s Hub delay: switches to 3s fallback interval
      //    and NEVER overlaps concurrent requests.
      transport.resetMetrics();
      transport.conversationDelay = const Duration(seconds: 4);
      transport.updatesDelay = const Duration(seconds: 4);
      transport.planDetailDelay = const Duration(seconds: 4);
      transport.isWebSocketConnected = false;
      await tester.pump();

      // t=3s: first fallback poll starts (takes 4s -> finishes at t=7s).
      await tester.pump(const Duration(seconds: 3));
      expect(transport.conversationCalls, 1);
      expect(transport.updatesCalls, 1);
      expect(transport.planDetailCalls, 1);

      // t=6s: still waiting for the 4s response -> zero duplicate calls.
      await tester.pump(const Duration(seconds: 3));
      expect(transport.conversationCalls, 1);
      expect(transport.updatesCalls, 1);
      expect(transport.planDetailCalls, 1);
      expect(transport.maxConversationConcurrent, 1);
      expect(transport.maxUpdatesConcurrent, 1);
      expect(transport.maxPlanDetailConcurrent, 1);

      // t=7s: first poll completes; t=10s: second poll starts.
      await tester.pump(const Duration(seconds: 4));
      expect(transport.conversationCalls, 2);
      expect(transport.updatesCalls, 2);
      expect(transport.planDetailCalls, 2);
      expect(transport.maxConversationConcurrent, 1);
      expect(transport.maxUpdatesConcurrent, 1);
      expect(transport.maxPlanDetailConcurrent, 1);

      // Let second poll finish cleanly.
      await tester.pump(const Duration(seconds: 4));
      expect(transport.conversationInFlight, 0);
      expect(transport.updatesInFlight, 0);
      expect(transport.planDetailInFlight, 0);

      // 3) Background pause: zero polls fire while hidden/paused.
      transport.conversationDelay = Duration.zero;
      transport.updatesDelay = Duration.zero;
      transport.planDetailDelay = Duration.zero;
      transport.resetMetrics();

      conn.add(const ConnectionLifecycleChanged(isForeground: false));
      await tester.pump();
      await tester.pump(const Duration(seconds: 30));
      expect(transport.conversationCalls, 0);
      expect(transport.updatesCalls, 0);
      expect(transport.planDetailCalls, 0);

      // 4) Foreground resume: each active domain poller runs one immediate
      //    catch-up poll and resumes scheduling.
      conn.add(const ConnectionLifecycleChanged(isForeground: true));
      await tester.pump();
      expect(transport.conversationCalls, 1);
      expect(transport.updatesCalls, 1);
      expect(transport.planDetailCalls, 1);

      await tester.pump(const Duration(seconds: 3));
      expect(transport.conversationCalls, 2);
      expect(transport.updatesCalls, 2);
      expect(transport.planDetailCalls, 2);

      unawaited(plans.close());
      unawaited(mainSession.close());
      unawaited(detail.close());
      unawaited(board.close());
      unawaited(conn.close());
    },
  );

  testWidgets(
    'SuperAgentGuiApp forwards AppLifecycleListener transitions to ConnectionBloc',
    (tester) async {
      final transport = _DelayedFakeTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      addTearDown(() => unawaited(conn.close()));

      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();
      expect(conn.state.isForeground, isTrue);

      // Desktop focus loss (`inactive`) keeps foreground active.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(conn.state.isForeground, isTrue);

      // Backgrounding (`hidden` -> `paused`) flips isForeground to false.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(conn.state.isForeground, isFalse);
      expect(conn.currentSession.isForeground, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(conn.state.isForeground, isFalse);

      // Returning to foreground (`paused` -> `hidden` -> `inactive` -> `resumed`)
      // flips isForeground back to true only on `resumed`.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(conn.state.isForeground, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(conn.state.isForeground, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(conn.state.isForeground, isTrue);
      expect(conn.currentSession.isForeground, isTrue);
    },
  );
}
