import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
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
      final loaded = await _until(
        insights,
        (s) => !s.isLoading && s.debugDoctor != null,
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
        await _until(insights, (s) => !s.isLoading && s.debugDoctor != null);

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
                  FTheme(data: systemCjkLightDesktopTheme, child: child!),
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
          find.byKey(const Key('shell.observability.doctorCard')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.queuesCard')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.observability.journalSection')),
          findsOneWidget,
        );
        expect(find.textContaining('SQLite ok'), findsOneWidget);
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
  });
}
