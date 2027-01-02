import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/state/async_data_slice.dart';
import 'package:superagent_gui/core/ui_labels.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/observability_stage.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

Future<S> _until<S>(BlocBase<S> bloc, bool Function(S) test) {
  if (test(bloc.state)) return Future.value(bloc.state);
  return bloc.stream.firstWhere(test).timeout(const Duration(seconds: 5));
}

class _ForbiddenDebugTransport extends FakeTransport {
  _ForbiddenDebugTransport({super.user});

  @override
  Future<DebugDoctorView> debugDoctor() async {
    throw const SuperAgentApiException(403, 'admin required');
  }

  @override
  Future<DebugQueuesView> debugQueues({
    String queue = 'all',
    String state = 'all',
    int limit = 30,
  }) async {
    throw const SuperAgentApiException(403, 'admin required');
  }

  @override
  Future<DebugJournalView> debugJournal({
    String? kindPrefix,
    String? ticketId,
    int limit = 40,
  }) async {
    throw const SuperAgentApiException(403, 'admin required');
  }
}

class _IsolatedFailureDebugTransport extends FakeTransport {
  _IsolatedFailureDebugTransport({this.onDebugQueues, this.onDebugJournal});

  final Future<DebugQueuesView> Function()? onDebugQueues;
  final Future<DebugJournalView> Function()? onDebugJournal;

  @override
  Future<DebugQueuesView> debugQueues({
    String queue = 'all',
    String state = 'all',
    int limit = 30,
  }) async {
    if (onDebugQueues != null) return onDebugQueues!();
    return super.debugQueues(queue: queue, state: state, limit: limit);
  }

  @override
  Future<DebugJournalView> debugJournal({
    String? kindPrefix,
    String? ticketId,
    int limit = 40,
  }) async {
    if (onDebugJournal != null) return onDebugJournal!();
    return super.debugJournal(
      kindPrefix: kindPrefix,
      ticketId: ticketId,
      limit: limit,
    );
  }
}

void main() {
  group('InsightsBloc debug diagnostics', () {
    test('admin connect loads doctor, queues, journal, supports prefix filter and bundle export', () async {
      final transport = FakeTransport()
        ..currentDebugDoctor = const DebugDoctorView(
          ok: false,
          code: 1,
          okCount: 4,
          warnCount: 1,
          failCount: 1,
          checks: [
            DebugDoctorCheck(
              id: 'db.integrity',
              severity: 'ok',
              summary: 'SQLite integrity_check = ok',
            ),
            DebugDoctorCheck(
              id: 'queues.dead',
              severity: 'fail',
              summary: '1 dead effect',
            ),
          ],
        )
        ..currentDebugQueues = const DebugQueuesView(
          effectCounts: DebugQueueCountsView(pending: 1, retrying: 0, dead: 1),
          outboxCounts: DebugQueueCountsView(pending: 0, retrying: 0, dead: 0),
          effects: [
            DebugQueueItemView(
              queue: 'effect',
              id: 9,
              state: 'dead',
              kind: 'relay',
              ticketId: 'T-101',
              attempts: 5,
              overdueMs: 12000,
              lastError: 'HTTP 502',
            ),
          ],
        )
        ..currentDebugJournal = const DebugJournalView(
          total: 2,
          limit: 40,
          entries: [
            TraceEntryView(
              seq: 12,
              at: 2000,
              kind: 'ticket.created',
              ticketId: 'T-101',
              data: {'role': 'coder'},
            ),
            TraceEntryView(
              seq: 13,
              at: 2100,
              kind: 'debug.queried',
              data: {'action': 'doctor'},
            ),
          ],
        );

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final insights = InsightsBloc(connection: conn);
      addTearDown(() async {
        await insights.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:7788',
          token: 'tok-alice',
        ),
      );
      await _until(insights, (s) => !s.isLoading && s.hasLoaded);
      // Staged loading: connect does not eagerly probe doctor/queues/journal.
      expect(transport.calls, isNot(contains('debug/doctor')));
      expect(transport.calls, isNot(contains('debug/queues:all:all')));
      expect(transport.calls, isNot(contains('debug/journal:')));

      insights.add(
        const InsightsObservabilityTabActivated(ObservabilitySubTab.health),
      );
      await _until(
        insights,
        (s) => !s.isDebugDoctorLoading && s.debugDoctor != null,
      );
      insights.add(
        const InsightsObservabilityTabActivated(
          ObservabilitySubTab.diagnostics,
        ),
      );
      final loaded = await _until(
        insights,
        (s) =>
            !s.isDebugQueuesLoading &&
            !s.isDebugJournalLoading &&
            s.debugQueues != null &&
            s.debugJournal != null,
      );
      expect(loaded.debugDoctor?.failCount, 1);
      expect(loaded.debugQueues?.effectCounts.dead, 1);
      expect(loaded.debugJournal?.entries.length, 2);
      expect(transport.calls, contains('debug/doctor'));
      expect(transport.calls, contains('debug/queues:all:all'));
      expect(transport.calls, contains('debug/journal:'));

      insights.add(const InsightsDebugRefreshed(journalKindPrefix: 'debug.'));
      final filtered = await _until(
        insights,
        (s) =>
            !s.isDebugLoading &&
            s.debugJournalKindPrefix == 'debug.' &&
            s.debugJournal?.entries.length == 1,
      );
      expect(filtered.debugJournal?.entries.single.kind, 'debug.queried');
      expect(transport.calls, contains('debug/journal:debug.'));

      insights.add(const InsightsDebugBundleExported(format: 'markdown'));
      final exportedMd = await _until(
        insights,
        (s) => !s.isExportingBundle && s.bundleExportNonce == 1,
      );
      expect(exportedMd.lastExportedBundle, contains('Diagnostic Bundle'));

      insights.add(const InsightsDebugBundleExported(format: 'json'));
      final exportedJson = await _until(
        insights,
        (s) => !s.isExportingBundle && s.bundleExportNonce == 2,
      );
      expect(exportedJson.lastExportedBundle, contains('"scope": "hub"'));
    });

    test(
      'non-admin session skips debug endpoints and 403/404 degrades gracefully',
      () async {
        final transport = _ForbiddenDebugTransport(
          user: const HubUser(login: 'bob', admin: false),
        );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final insights = InsightsBloc(connection: conn);
        addTearDown(() async {
          await insights.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-bob',
          ),
        );
        insights.add(const InsightsDecisionsStageActivated());
        insights.add(
          const InsightsObservabilityTabActivated(ObservabilitySubTab.health),
        );
        insights.add(
          const InsightsObservabilityTabActivated(
            ObservabilitySubTab.diagnostics,
          ),
        );
        final loaded = await _until(
          insights,
          (s) => !s.isLoading && s.decisionLog.isNotEmpty,
        );
        expect(loaded.debugDoctor, isNull);
        expect(loaded.debugQueues, isNull);
        expect(loaded.debugJournal, isNull);
        expect(conn.state.errorMessage, isNull);
      },
    );
  });

  group('ObservabilityStage widget', () {
    testWidgets(
      'renders admin debug panels, filters journal, and copies exported bundle',
      (tester) async {
        String? copiedText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>;
                copiedText = args['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final transport = FakeTransport()
          ..currentDebugDoctor = const DebugDoctorView(
            ok: true,
            code: 0,
            okCount: 5,
            warnCount: 0,
            failCount: 0,
            checks: [
              DebugDoctorCheck(
                id: 'db.integrity',
                severity: 'ok',
                summary: 'SQLite ok',
              ),
            ],
          )
          ..currentDebugQueues = const DebugQueuesView(
            effectCounts: DebugQueueCountsView(
              pending: 0,
              retrying: 1,
              dead: 0,
            ),
            outboxCounts: DebugQueueCountsView(
              pending: 0,
              retrying: 0,
              dead: 0,
            ),
            effects: [
              DebugQueueItemView(
                queue: 'effect',
                id: 3,
                state: 'retrying',
                kind: 'launch',
                attempts: 2,
                lastError: 'timeout',
              ),
            ],
          )
          ..currentDebugJournal = const DebugJournalView(
            total: 1,
            limit: 40,
            entries: [
              TraceEntryView(
                seq: 7,
                at: 1000,
                kind: 'ticket.created',
                ticketId: 'T-101',
                data: {'role': 'coder'},
              ),
            ],
          );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final insights = InsightsBloc(connection: conn);
        final layout = ShellLayoutCubit();
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await layout.close();
          await insights.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(insights, (s) => !s.isLoading && s.hasLoaded);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: insights),
              BlocProvider.value(value: layout),
            ],
            child: MaterialApp(
              builder: (context, child) =>
                  AppTheme(data: systemCjkLightDesktopTheme, child: child!),
              home: Scaffold(
                body: BlocBuilder<InsightsBloc, InsightsState>(
                  builder: (context, state) => ObservabilityStage(
                    conn: conn.state,
                    insights: state,
                    scrollController: scrollController,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.subTabs')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.tab.overview')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.tab.health')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.tab.diagnostics')),
          findsOneWidget,
        );

        // Switch to Health & Doctor tab.
        await tester.tap(
          find.byKey(const Key('shell.observability.tab.health')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.doctorCard')),
          findsOneWidget,
        );
        expect(find.textContaining('SQLite ok'), findsOneWidget);

        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.exportBundleMd')),
        );
        await tester.tap(
          find.byKey(const Key('shell.observability.exportBundleMd')),
        );
        await tester.pumpAndSettle();

        expect(copiedText, contains('Diagnostic Bundle'));
        expect(
          find.byKey(const Key('shell.observability.bundleCopiedHint')),
          findsOneWidget,
        );

        // Switch to Queues & Event Journal tab.
        await tester.tap(
          find.byKey(const Key('shell.observability.tab.diagnostics')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.queuesCard')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.journalSection')),
          findsOneWidget,
        );
        expect(find.text('外部同步 / 消息投递队列监控'), findsOneWidget);
        expect(
          find.text(
            '外部同步：待处理 0 · 重试中 1 · 已失败 0   |   消息投递：待处理 0 · 重试中 0 · 已失败 0',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('[外部同步/重试中] #3 启动执行器'), findsOneWidget);
        expect(find.textContaining('launch'), findsNothing);
        expect(find.text('全局事件流（共 1 条）'), findsOneWidget);
        expect(find.textContaining('Journal'), findsNothing);
        expect(find.textContaining('#7 · 创建工单 · T-101'), findsOneWidget);
        expect(find.textContaining('ticket.created'), findsNothing);
        expect(find.textContaining('timeout'), findsOneWidget);
      },
    );

    testWidgets(
      'Overview tab displays total ticket count and expands past 10 rows',
      (tester) async {
        final tickets = List<TicketUsageItem>.generate(
          14,
          (i) => TicketUsageItem(
            ticketId: 'T-${100 + i}',
            title: '工单 ${i + 1}',
            runs: i + 1,
            inputTokens: 1000,
            outputTokens: 500,
            costUsd: (14 - i) * 0.01,
            durationMs: 5000,
          ),
        );
        final transport = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final insights = InsightsBloc(connection: conn);
        final layout = ShellLayoutCubit();
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await layout.close();
          await insights.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: insights),
              BlocProvider.value(value: layout),
            ],
            child: MaterialApp(
              builder: (context, child) =>
                  AppTheme(data: systemCjkLightDesktopTheme, child: child!),
              home: Scaffold(
                body: ObservabilityStage(
                  conn: const HubConnectionState(
                    phase: HubConnectionPhase.connected,
                    hubUrl: 'http://localhost:7788',
                    token: 'tok-alice',
                    user: HubUser(login: 'alice', admin: true),
                  ),
                  insights: InsightsState(
                    hasLoaded: true,
                    usageSlice: AsyncDataSlice(
                      data: UsageSummaryView(
                        runs: 105,
                        inputTokens: 14000,
                        outputTokens: 7000,
                        costUsd: 1.05,
                        durationMs: 70000,
                        tickets: tickets,
                      ),
                      hasLoaded: true,
                    ),
                  ),
                  scrollController: scrollController,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('按工单消耗排行（共 14 个）'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.observability.ticketUsage.T-100')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.ticketUsage.T-113')),
          findsNothing,
        );

        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.toggleAllTickets')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.observability.toggleAllTickets')),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.ticketUsage.T-113')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.observability.ticketUsage.T-113')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'non-admin hides Queues & Event Journal tab and admin debug controls, and Health tab shows anomaly badge',
      (tester) async {
        final transport = _ForbiddenDebugTransport(
          user: const HubUser(login: 'bob', admin: false),
        );
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final insights = InsightsBloc(connection: conn);
        final layout = ShellLayoutCubit();
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await layout.close();
          await insights.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: insights),
              BlocProvider.value(value: layout),
            ],
            child: MaterialApp(
              builder: (context, child) =>
                  AppTheme(data: systemCjkLightDesktopTheme, child: child!),
              home: Scaffold(
                body: ObservabilityStage(
                  conn: const HubConnectionState(
                    phase: HubConnectionPhase.connected,
                    hubUrl: 'http://localhost:7788',
                    token: 'tok-bob',
                    user: HubUser(login: 'bob', admin: false),
                    hubStatus: HubStatus(
                      code: 1,
                      items: [
                        HubStatusItem(
                          kind: 'assignment_silent',
                          ticketId: 'T-202',
                          reason: 'silent > 5m',
                        ),
                      ],
                    ),
                  ),
                  insights: const InsightsState(hasLoaded: true),
                  scrollController: scrollController,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.tab.overview')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.tab.health')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.tab.diagnostics')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.observability.healthAnomalyBadge')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.observability.healthAnomalyBadge')),
            matching: find.text('1'),
          ),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.observability.tab.health')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.doctorCard')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.observability.debugRefresh')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.observability.queuesCard')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.observability.journalSection')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Queues & Event Journal tab supports filtering, pagination beyond 10/20 rows, and expanding journal metadata',
      (tester) async {
        final manyEffects = List<DebugQueueItemView>.generate(
          25,
          (i) => DebugQueueItemView(
            queue: 'effect',
            id: i + 1,
            state: i.isEven ? 'dead' : 'retrying',
            kind: 'relay',
            ticketId: 'T-${200 + i}',
            attempts: 2,
          ),
        );
        final manyOutbox = List<DebugQueueItemView>.generate(
          5,
          (i) => DebugQueueItemView(
            queue: 'outbox',
            id: 100 + i,
            state: 'pending',
            kind: 'role_card',
            ticketId: 'T-300',
            attempts: 1,
          ),
        );
        final manyJournalEntries = List<TraceEntryView>.generate(
          45,
          (i) => TraceEntryView(
            seq: i + 1,
            at: 1000 + i * 10,
            kind: i == 0 ? 'ticket.created' : 'assignment.started',
            ticketId: i < 25 ? 'T-101' : 'T-999',
            data: i == 0
                ? const {
                    'k1': 'v1',
                    'k2': 'v2',
                    'k3': 'v3',
                    'k4': 'v4',
                    'k5': 'hidden_until_expanded',
                    'k6': 'sixth_metadata_field',
                  }
                : {'index': '$i'},
          ),
        );

        final transport = FakeTransport()
          ..currentDebugQueues = DebugQueuesView(
            effectCounts: const DebugQueueCountsView(
              pending: 0,
              retrying: 12,
              dead: 13,
            ),
            outboxCounts: const DebugQueueCountsView(
              pending: 5,
              retrying: 0,
              dead: 0,
            ),
            effects: manyEffects,
            outbox: manyOutbox,
          )
          ..currentDebugJournal = DebugJournalView(
            total: manyJournalEntries.length,
            limit: 40,
            entries: manyJournalEntries,
          );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final insights = InsightsBloc(connection: conn);
        final layout = ShellLayoutCubit();
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await layout.close();
          await insights.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(insights, (s) => !s.isLoading && s.hasLoaded);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: insights),
              BlocProvider.value(value: layout),
            ],
            child: MaterialApp(
              builder: (context, child) =>
                  AppTheme(data: systemCjkLightDesktopTheme, child: child!),
              home: Scaffold(
                body: BlocBuilder<InsightsBloc, InsightsState>(
                  builder: (context, state) => ObservabilityStage(
                    conn: conn.state,
                    insights: state,
                    scrollController: scrollController,
                    initialTab: ObservabilitySubTab.diagnostics,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Queue items past row 10 are visible without silent truncation.
        expect(
          find.byKey(const Key('shell.observability.queueItem.effect.15')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.queuesLoadMore')),
          findsOneWidget,
        );

        // Load more queues -> increases limit from 20 to 40, revealing item 25.
        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.queuesLoadMore')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.observability.queuesLoadMore')),
        );
        await tester.pumpAndSettle();
        expect(insights.state.debugQueuesLimit, 40);
        expect(
          find.byKey(const Key('shell.observability.queueItem.effect.25')),
          findsOneWidget,
        );

        // Filter queues by queue=effect and state=dead.
        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.queueFilter.effect')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.observability.queueFilter.effect')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.observability.queueStateFilter.dead')),
        );
        await tester.pumpAndSettle();
        expect(transport.calls, contains('debug/queues:effect:dead'));
        expect(
          find.byKey(const Key('shell.observability.queueItem.outbox.100')),
          findsNothing,
        );

        // Journal entries past row 20 are rendered (initial limit 40), and load more unlocks row 45.
        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.journalEntry.25')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.observability.journalEntry.25')),
          findsOneWidget,
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.journalLoadMore')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.observability.journalLoadMore')),
        );
        await tester.pumpAndSettle();
        expect(insights.state.debugJournalLimit, 80);
        expect(
          find.byKey(const Key('shell.observability.journalEntry.45')),
          findsOneWidget,
        );

        // Expand journal entry #1 to reveal keys past take(4).
        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.journalEntry.toggle.1')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('hidden_until_expanded'), findsNothing);
        await tester.tap(
          find.byKey(const Key('shell.observability.journalEntry.toggle.1')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.observability.journalEntry.details.1')),
          findsOneWidget,
        );
        expect(find.textContaining('hidden_until_expanded'), findsOneWidget);
        expect(find.textContaining('sixth_metadata_field'), findsOneWidget);

        // Filter journal by ticketId.
        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.journalTicketFilter')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.observability.journalTicketFilter')),
          'T-999',
        );
        await tester.tap(
          find.byKey(const Key('shell.observability.journalTicketApply')),
        );
        await tester.pumpAndSettle();
        expect(insights.state.debugJournalTicketId, 'T-999');
        expect(
          find.byKey(const Key('shell.observability.journalEntry.1')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.observability.journalEntry.26')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Queues and Journal show loading skeletons while fetching and AsyncErrorCard with working retry on isolated RPC failures',
      (tester) async {
        var queuesCalls = 0;
        var journalCalls = 0;
        final transport = _IsolatedFailureDebugTransport(
          onDebugQueues: () async {
            queuesCalls++;
            if (queuesCalls == 1) {
              throw const SuperAgentApiException(500, 'queues rpc down');
            }
            return const DebugQueuesView(
              effectCounts: DebugQueueCountsView(
                pending: 1,
                retrying: 0,
                dead: 0,
              ),
              effects: [
                DebugQueueItemView(
                  queue: 'effect',
                  id: 42,
                  state: 'pending',
                  kind: 'launch',
                ),
              ],
            );
          },
          onDebugJournal: () async {
            journalCalls++;
            if (journalCalls == 1) {
              throw const SuperAgentApiException(502, 'journal rpc down');
            }
            return const DebugJournalView(
              total: 1,
              limit: 40,
              entries: [
                TraceEntryView(
                  seq: 99,
                  at: 5000,
                  kind: 'ticket.created',
                  ticketId: 'T-500',
                ),
              ],
            );
          },
        );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final insights = InsightsBloc(connection: conn);
        final layout = ShellLayoutCubit();
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await layout.close();
          await insights.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        // 1. Verify loading skeletons when debug queues & journal are loading with null data.
        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: insights),
              BlocProvider.value(value: layout),
            ],
            child: MaterialApp(
              builder: (context, child) =>
                  AppTheme(data: systemCjkLightDesktopTheme, child: child!),
              home: Scaffold(
                body: ObservabilityStage(
                  conn: const HubConnectionState(
                    phase: HubConnectionPhase.connected,
                    hubUrl: 'http://localhost:7788',
                    token: 'tok-alice',
                    user: HubUser(login: 'alice', admin: true),
                  ),
                  insights: const InsightsState(
                    isLoading: true,
                    isDebugQueuesLoading: true,
                    isDebugJournalLoading: true,
                  ),
                  scrollController: scrollController,
                  initialTab: ObservabilitySubTab.diagnostics,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.observability.queuesCard.loading')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.journalSection.loading')),
          findsOneWidget,
        );

        // 2. Connect with failing queues & journal RPCs while Doctor succeeds.
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(
          insights,
          (s) =>
              s.hasLoaded &&
              !s.isLoading &&
              !s.isDebugQueuesLoading &&
              !s.isDebugJournalLoading,
        );
        expect(insights.state.debugDoctor, isNull);
        expect(insights.state.debugQueuesError, isNotNull);
        expect(insights.state.debugJournalError, isNotNull);
        expect(insights.state.debugError, isNotNull);

        insights.add(
          const InsightsObservabilityTabActivated(ObservabilitySubTab.health),
        );
        await _until(
          insights,
          (s) => !s.isDebugDoctorLoading && s.debugDoctor != null,
        );
        expect(insights.state.debugDoctor, isNotNull);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: insights),
              BlocProvider.value(value: layout),
            ],
            child: MaterialApp(
              builder: (context, child) =>
                  AppTheme(data: systemCjkLightDesktopTheme, child: child!),
              home: Scaffold(
                body: BlocBuilder<InsightsBloc, InsightsState>(
                  builder: (context, state) => ObservabilityStage(
                    conn: conn.state,
                    insights: state,
                    scrollController: scrollController,
                    initialTab: ObservabilitySubTab.diagnostics,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.queuesCard.error')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.journalSection.error')),
          findsOneWidget,
        );

        // Retry queues -> recovers independently while journal error remains.
        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.queuesRetry')),
        );
        await tester.tap(
          find.byKey(const Key('shell.observability.queuesRetry')),
        );
        await tester.pumpAndSettle();
        expect(insights.state.debugQueuesError, isNull);
        expect(insights.state.debugJournalError, isNotNull);
        expect(
          find.byKey(const Key('shell.observability.queueItem.effect.42')),
          findsOneWidget,
        );

        // Retry journal -> recovers as well.
        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.journalRetry')),
        );
        await tester.tap(
          find.byKey(const Key('shell.observability.journalRetry')),
        );
        await tester.pumpAndSettle();
        expect(insights.state.debugJournalError, isNull);
        expect(insights.state.debugError, isNull);
        expect(
          find.byKey(const Key('shell.observability.journalEntry.99')),
          findsOneWidget,
        );
      },
    );
  });

  group('Observability and memory UI label helpers', () {
    test('translates journal event kinds, queue item kinds, and memory scope hints with safe fallbacks', () {
      expect(traceEventLabel('ticket.created'), '创建工单');
      expect(traceEventLabel('ticket.ended'), '工单已结束');
      expect(traceEventLabel('ticket.closed'), '工单已关闭');
      expect(traceEventLabel('debug.queried'), '诊断查询');
      expect(traceEventLabel('custom.unknown_event'), 'custom.unknown_event');

      expect(queueItemKindLabel('launch'), '启动执行器');
      expect(queueItemKindLabel('relay'), '中转汇报');
      expect(queueItemKindLabel('review_deadline'), '审核超时兜底');
      expect(
        queueItemKindLabel('custom.unknown_queue'),
        'custom.unknown_queue',
      );

      expect(formatObservabilityJournalHeading(total: 3), '全局事件流（共 3 条）');
      expect(formatObservabilityJournalHeading(), '全局事件流');

      expect(memoryScopeIdHint('unknown'), '输入适用对象');
      expect(memoryScopeIdHint('unknown'), isNot(contains('scopeId')));
    });

    test('extractDoctorHintCommands and formatDoctorDetailsSummary parse doctor metadata', () {
      expect(
        extractDoctorHintCommands(
          'codex: run `codex login` (or set OPENAI_API_KEY); claude_code: run `claude auth login` and `codex login`',
        ),
        ['codex login', 'claude auth login'],
      );
      // Real src/hub/inspect/doctor.ts:307 hint: bare tool names (`claude`,
      // `codex`, `pi`) must NOT become copyable command chips.
      expect(
        extractDoctorHintCommands(
          'Install Claude Code (`claude`), Codex (`codex`), or `pi`, then run `superagent setup`.',
        ),
        ['superagent setup'],
      );
      expect(
        extractDoctorHintCommands(
          'Fix workers.yaml or regenerate it with `superagent init --force`.',
        ),
        ['superagent init --force'],
      );
      expect(extractDoctorHintCommands(null), isEmpty);
      expect(extractDoctorHintCommands('no backticks here'), isEmpty);

      expect(
        formatDoctorDetailsSummary(const {
          'runtimes': [
            {
              'agent': 'claude_code',
              'available': true,
              'authStatus': 'authenticated',
            },
            {
              'agent': 'codex',
              'available': true,
              'authStatus': 'unauthenticated',
            },
          ],
        }),
        'runtimes: claude_code: authenticated, codex: unauthenticated',
      );
      expect(
        formatDoctorDetailsSummary(const {
          'status': 'degraded',
          'degradedReasons': ['no_api_key'],
        }),
        'status: degraded · degradedReasons: no_api_key',
      );
      // All-zero queue count maps must be omitted (never `effect: 3 items`).
      expect(
        formatDoctorDetailsSummary(const {
          'effect': {'pending': 0, 'retrying': 0, 'dead': 0},
          'outbox': {'pending': 0, 'retrying': 0, 'dead': 0},
        }),
        isNull,
      );
      // Non-zero queue count maps render actual localized counts.
      expect(
        formatDoctorDetailsSummary(const {
          'effect': {'pending': 0, 'retrying': 2, 'dead': 1},
          'outbox': {'pending': 0, 'retrying': 0, 'dead': 0},
        }),
        '外部同步: 重试中 2 / 已失败 1',
      );
      // List<Map> details render clean identifiers instead of Map.toString().
      expect(
        formatDoctorDetailsSummary(const {
          'items': [
            {'assignmentId': 'A-1', 'ticketId': 'T-10', 'status': 'running'},
            {'planSlug': 'deploy-v2', 'stepKey': 'migrate', 'ticketId': 'T-99'},
          ],
        }),
        'items: A-1 (T-10), deploy-v2/migrate (T-99)',
      );
      expect(formatDoctorDetailsSummary(null), isNull);
      expect(formatDoctorDetailsSummary(const {}), isNull);
    });
  });

  group('Doctor card remediation hints', () {
    testWidgets(
      '_DoctorCard renders hints for warn/fail checks, extracts copyable CLI commands, hides ok-check details, and avoids narrow-viewport overflow',
      (tester) async {
        String? copiedText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>;
                copiedText = args['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final transport = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final insights = InsightsBloc(connection: conn);
        final layout = ShellLayoutCubit();
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await layout.close();
          await insights.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        tester.view.physicalSize = const Size(340, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: insights),
              BlocProvider.value(value: layout),
            ],
            child: MaterialApp(
              builder: (context, child) =>
                  AppTheme(data: systemCjkLightDesktopTheme, child: child!),
              home: Scaffold(
                body: ObservabilityStage(
                  conn: const HubConnectionState(
                    phase: HubConnectionPhase.connected,
                    hubUrl: 'http://localhost:7788',
                    token: 'tok-alice',
                    user: HubUser(login: 'alice', admin: true),
                  ),
                  insights: const InsightsState(
                    hasLoaded: true,
                    debugDoctor: DebugDoctorView(
                      ok: false,
                      code: 1,
                      okCount: 2,
                      warnCount: 1,
                      failCount: 1,
                      checks: [
                        DebugDoctorCheck(
                          id: 'workers_config',
                          severity: 'ok',
                          summary: '1 worker profile configured',
                          hint: 'ignored on ok check',
                          details: {
                            'profileCount': 1,
                            'profileIds': ['claude-local'],
                          },
                        ),
                        DebugDoctorCheck(
                          id: 'queues_health',
                          severity: 'ok',
                          summary: 'Queues healthy (pending effects: 0, pending outbox: 0)',
                          details: {
                            'effect': {'pending': 0, 'retrying': 0, 'dead': 0},
                            'outbox': {'pending': 0, 'retrying': 0, 'dead': 0},
                          },
                        ),
                        DebugDoctorCheck(
                          id: 'runtime_clis',
                          severity: 'warn',
                          summary: 'Agent CLI auth required: claude_code 1.2.3 [authenticated], codex 0.42.0 [unauthenticated]',
                          hint: 'codex: run `codex login` (or set OPENAI_API_KEY)',
                          details: {
                            'runtimes': [
                              {
                                'agent': 'claude_code',
                                'available': true,
                                'authStatus': 'authenticated',
                              },
                              {
                                'agent': 'codex',
                                'available': true,
                                'authStatus': 'unauthenticated',
                              },
                            ],
                          },
                        ),
                        DebugDoctorCheck(
                          id: 'workers_yaml',
                          severity: 'fail',
                          summary: 'workers.yaml failed to load',
                          hint: 'Fix workers.yaml or regenerate it with `superagent init --force --very-long-flag-name-for-narrow-viewport-check`.',
                          details: {'error': 'YAML parse error'},
                        ),
                      ],
                    ),
                  ),
                  scrollController: scrollController,
                  initialTab: ObservabilitySubTab.health,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);

        // OK checks do not show remediation hint blocks or redundant details.
        expect(
          find.byKey(
            const Key('shell.observability.doctor.hint.workers_config'),
          ),
          findsNothing,
        );
        expect(
          find.byKey(
            const Key('shell.observability.doctor.details.workers_config'),
          ),
          findsNothing,
        );
        expect(
          find.byKey(
            const Key('shell.observability.doctor.details.queues_health'),
          ),
          findsNothing,
        );
        expect(find.textContaining('3 items'), findsNothing);

        // WARN check shows hint, compact details, and copyable `codex login` chip.
        expect(
          find.byKey(const Key('shell.observability.doctor.hint.runtime_clis')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('shell.observability.doctor.details.runtime_clis'),
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            'runtimes: claude_code: authenticated, codex: unauthenticated',
          ),
          findsOneWidget,
        );
        final codexCopyBtn = find.byKey(
          const Key('shell.observability.doctor.copyCmd.runtime_clis.0'),
        );
        expect(codexCopyBtn, findsOneWidget);
        await tester.ensureVisible(codexCopyBtn);
        await tester.pumpAndSettle();
        await tester.tap(codexCopyBtn);
        await tester.pumpAndSettle();
        expect(copiedText, 'codex login');

        // FAIL check shows hint, details, and copyable long command chip without overflow.
        expect(
          find.byKey(const Key('shell.observability.doctor.hint.workers_yaml')),
          findsOneWidget,
        );
        expect(find.textContaining('error: YAML parse error'), findsOneWidget);
        final initCopyBtn = find.byKey(
          const Key('shell.observability.doctor.copyCmd.workers_yaml.0'),
        );
        expect(initCopyBtn, findsOneWidget);
        await tester.ensureVisible(initCopyBtn);
        await tester.tap(initCopyBtn);
        await tester.pumpAndSettle();
        expect(
          copiedText,
          'superagent init --force --very-long-flag-name-for-narrow-viewport-check',
        );
      },
    );
  });
}
