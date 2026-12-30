import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/protocol/superagent_client.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/artifact_search_query.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

class _ControlledDeliverableSearchTransport extends FakeTransport {
  final Future<List<DeliverableView>> Function({
    String? ticketId,
    String? project,
    String? query,
    int? limit,
    bool? includeBody,
    int? reportId,
  })?
  onSearch;

  _ControlledDeliverableSearchTransport({this.onSearch});

  @override
  Future<List<DeliverableView>> deliverables({
    String? ticketId,
    int? planId,
    String? project,
    String? query,
    int? limit,
    bool? includeBody,
    int? reportId,
  }) async {
    if (query != null && query.trim().isNotEmpty && onSearch != null) {
      deliverablesCalls.add((
        ticketId: ticketId,
        planId: planId,
        project: project,
        query: query,
        limit: limit,
        includeBody: includeBody,
        reportId: reportId,
      ));
      return onSearch!(
        ticketId: ticketId,
        project: project,
        query: query,
        limit: limit,
        includeBody: includeBody,
        reportId: reportId,
      );
    }
    return super.deliverables(
      ticketId: ticketId,
      planId: planId,
      project: project,
      query: query,
      limit: limit,
      includeBody: includeBody,
      reportId: reportId,
    );
  }
}

void main() {
  group('SuperAgentClient.deliverables search parameters', () {
    test(
      'forwards trimmed query and project alongside includeBody: false',
      () async {
        final captured = <({String op, Map<String, dynamic> body})>[];
        final mockHttp = MockClient((req) async {
          final op = req.url.path.replaceFirst('/api/v1/', '');
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          captured.add((op: op, body: body));
          return http.Response(
            jsonEncode({'deliverables': []}),
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        });
        final client = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:7788',
          token: 'tok-test',
          httpClient: mockHttp,
        );

        await client.deliverables(
          project: ' acme/db ',
          query: ' SQLite lock timeout ',
          limit: 50,
          includeBody: false,
        );

        expect(captured.length, 1);
        expect(captured.single.op, 'deliverables');
        expect(captured.single.body, {
          'project': 'acme/db',
          'query': 'SQLite lock timeout',
          'limit': 50,
          'includeBody': false,
        });
        await client.close();
      },
    );
  });

  group('extractDeliverableRemoteSearchQuery & mergeArtifactSearchMatches', () {
    test('extracts only positive free-text tokens', () {
      expect(
        extractDeliverableRemoteSearchQuery(parseArtifactSearchQuery('')),
        isNull,
      );
      expect(
        extractDeliverableRemoteSearchQuery(
          parseArtifactSearchQuery('type:report project:acme -draft'),
        ),
        isNull,
      );
      expect(
        extractDeliverableRemoteSearchQuery(
          parseArtifactSearchQuery('type:report -draft "SQLite lock" timeout'),
        ),
        'SQLite lock timeout',
      );
    });

    test('merges local and remote results by reportId, preserves qualifiers & negations, and flags body-only hits', () {
      const localHit = DeliverableView(
        reportId: 1,
        ticketId: 'T-1',
        assignmentId: 'A-1',
        status: 'ready',
        kind: 'report',
        project: 'acme/db',
        title: 'SQLite Lock Timeout Investigation',
        hasBody: true,
        at: 3000,
      );
      const bodyOnlyReport = DeliverableView(
        reportId: 2,
        ticketId: 'T-2',
        assignmentId: 'A-2',
        status: 'ready',
        kind: 'report',
        project: 'acme/db',
        title: 'Connection Pool Tuning',
        hasBody: true,
        at: 2000,
      );
      const bodyOnlySummaryWrongKind = DeliverableView(
        reportId: 3,
        ticketId: 'T-3',
        assignmentId: 'A-3',
        status: 'ready',
        kind: 'summary',
        project: 'acme/db',
        title: 'WAL Migration Summary',
        hasBody: true,
        at: 1500,
      );
      const bodyOnlyNegatedTitle = DeliverableView(
        reportId: 4,
        ticketId: 'T-4',
        assignmentId: 'A-4',
        status: 'ready',
        kind: 'report',
        project: 'acme/db',
        title: 'Draft Connection Notes',
        hasBody: true,
        at: 1000,
      );

      final parsed = parseArtifactSearchQuery(
        'type:report project:acme/db -draft timeout',
      );
      final merged = mergeArtifactSearchMatches(
        query: parsed,
        localArtifacts: const [localHit, bodyOnlyReport],
        remoteArtifacts: const [
          localHit,
          bodyOnlyReport,
          bodyOnlySummaryWrongKind,
          bodyOnlyNegatedTitle,
        ],
        resolveProject: (d) => d.project,
      );

      expect(merged.map((m) => m.deliverable.reportId).toList(), [1, 2]);
      expect(merged[0].matchedByBody, isFalse);
      expect(merged[1].matchedByBody, isTrue);
    });
  });

  group('TicketDetailBloc debounced Hub deliverable search', () {
    test('debounces rapid typing to one request, discards stale out-of-order responses, and clears without extra Hub call', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final firstCompleter = Completer<List<DeliverableView>>();
      final secondCompleter = Completer<List<DeliverableView>>();
      final searchQueries = <String>[];

      final fake = _ControlledDeliverableSearchTransport(
        onSearch:
            ({ticketId, project, query, limit, includeBody, reportId}) async {
              expect(includeBody, isFalse);
              searchQueries.add(query!);
              if (query == 'first') {
                return firstCompleter.future;
              }
              return secondCompleter.future;
            },
      );
      fake.currentDeliverables = const [
        DeliverableView(
          reportId: 10,
          ticketId: 'T-10',
          assignmentId: 'A-10',
          status: 'ready',
          kind: 'report',
          title: 'Cached Summary',
          body: 'Body text',
          at: 1000,
        ),
      ];

      final connection = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final board = TicketBoardCubit(connection: connection);
      final detail = TicketDetailBloc(
        connection: connection,
        board: board,
        deliverableSearchDebounceDuration: const Duration(milliseconds: 40),
      );
      addTearDown(() async {
        await detail.close();
        await board.close();
        await connection.close();
      });

      connection.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:4242',
          token: 'tok',
        ),
      );
      await connection.stream.firstWhere((s) => s.isConnected);

      detail.add(const GlobalDeliverablesRequested());
      await detail.stream.firstWhere((s) => s.globalDeliverablesLoaded);

      // Rapid typing within debounce window issues at most one Hub call.
      detail.add(const DeliverableSearchChanged(query: 'f'));
      detail.add(const DeliverableSearchChanged(query: 'fi'));
      detail.add(const DeliverableSearchChanged(query: 'first'));
      await detail.stream.firstWhere(
        (s) => s.deliverableSearchQuery == 'first' && s.searchingDeliverables,
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(searchQueries, ['first']);

      // Start a newer search before the first Hub response arrives.
      detail.add(const DeliverableSearchChanged(query: 'second'));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(searchQueries, ['first', 'second']);

      // Resolve second first, then resolve stale first -> stale must be discarded.
      const secondHit = DeliverableView(
        reportId: 202,
        ticketId: 'T-202',
        assignmentId: 'A-202',
        status: 'ready',
        kind: 'report',
        title: 'Second Hit',
        hasBody: true,
        at: 2000,
      );
      const staleHit = DeliverableView(
        reportId: 101,
        ticketId: 'T-101',
        assignmentId: 'A-101',
        status: 'ready',
        kind: 'report',
        title: 'Stale First Hit',
        hasBody: true,
        at: 1500,
      );

      secondCompleter.complete([secondHit]);
      await detail.stream.firstWhere((s) => !s.searchingDeliverables);
      expect(detail.state.deliverableSearchResults.map((d) => d.reportId), [
        202,
      ]);

      firstCompleter.complete([staleHit]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(detail.state.deliverableSearchResults.map((d) => d.reportId), [
        202,
      ]);

      // Clearing search immediately resets remote state without extra Hub call.
      final callsBeforeClear = fake.deliverablesCalls.length;
      detail.add(const DeliverableSearchCleared());
      await detail.stream.firstWhere((s) => s.deliverableSearchQuery == null);
      expect(detail.state.deliverableSearchResults, isEmpty);
      expect(detail.state.searchingDeliverables, isFalse);
      expect(detail.state.globalDeliverables.length, 1);
      expect(fake.deliverablesCalls.length, callsBeforeClear);
    });
  });

  group('DeliverablesLibraryView & QuickSearchOverlay body search UI', () {
    testWidgets(
      'DeliverablesLibraryView finds body-only matches, suppresses premature zero-match copy, combines qualifiers, and handles retryable errors',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        var failSearch = false;
        Completer<List<DeliverableView>>? pendingSearch;

        final allDeliverables = const [
          DeliverableView(
            reportId: 901,
            ticketId: 'SA-1042',
            ticketTitle: 'DB pool incident',
            assignmentId: 'A-901',
            status: 'ready',
            kind: 'report',
            project: 'acme/db',
            role: 'backend',
            title: 'Connection Pool Diagnostics',
            body: 'Root cause: SQLite lock timeout under write bursts.',
            at: 3000,
          ),
          DeliverableView(
            reportId: 902,
            ticketId: 'SA-1038',
            ticketTitle: 'WAL migration',
            assignmentId: 'A-902',
            status: 'ready',
            kind: 'summary',
            project: 'acme/db',
            role: 'backend',
            title: 'WAL Migration Summary',
            body: 'Observed SQLite lock timeout drop by 94% after WAL mode.',
            at: 2000,
          ),
          DeliverableView(
            reportId: 903,
            ticketId: 'SA-1019',
            ticketTitle: 'Frontend layout',
            assignmentId: 'A-903',
            status: 'ready',
            kind: 'report',
            project: 'acme/web',
            role: 'frontend',
            title: 'SQLite lock timeout UI note',
            body: 'Local title match for error resilience test.',
            at: 1000,
          ),
        ];

        final fake = _ControlledDeliverableSearchTransport(
          onSearch:
              ({ticketId, project, query, limit, includeBody, reportId}) async {
                if (failSearch) {
                  throw Exception('hub search unavailable');
                }
                if (pendingSearch != null) {
                  return pendingSearch.future;
                }
                final q = query!.toLowerCase();
                return allDeliverables
                    .where((d) {
                      if (project != null &&
                          project.isNotEmpty &&
                          (d.project ?? '').toLowerCase() !=
                              project.toLowerCase()) {
                        return false;
                      }
                      return (d.title ?? '').toLowerCase().contains(q) ||
                          (d.body ?? '').toLowerCase().contains(q);
                    })
                    .map((d) => d.copyWithBody(null, hasBody: true))
                    .toList();
              },
        );
        fake.currentDeliverables = allDeliverables;

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
        );
        await tester.pumpAndSettle();
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:4242',
            token: 'test-token',
          ),
        );
        await tester.pumpAndSettle();

        layoutCubit.openWork(mode: 'artifacts');
        await tester.pumpAndSettle();

        final searchField = find.byKey(
          const Key('shell.rightPanel.artifactsSearch'),
        );

        // 1. In-flight Hub search suppresses zero-match copy until completion.
        pendingSearch = Completer<List<DeliverableView>>();
        await tester.enterText(searchField, 'write bursts');
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.textContaining('没有匹配当前筛选条件的产物'), findsNothing);
        expect(
          find.byKey(const Key('shell.rightPanel.artifactsSearching')),
          findsOneWidget,
        );

        // Advance past 250ms debounce so request fires, then complete it.
        await tester.pump(const Duration(milliseconds: 250));
        pendingSearch.complete([
          allDeliverables[0].copyWithBody(null, hasBody: true),
        ]);
        pendingSearch = null;
        await tester.pumpAndSettle();

        expect(find.text('Connection Pool Diagnostics'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.inspector.deliverable.901.bodyMatch')),
          findsOneWidget,
        );
        expect(find.textContaining('已包含产物正文搜索'), findsOneWidget);

        // 2. Combining type:report + project:acme/db + body keyword returns only matching report.
        await tester.enterText(
          searchField,
          'type:report project:acme/db "SQLite lock timeout"',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('Connection Pool Diagnostics'), findsOneWidget);
        expect(find.text('WAL Migration Summary'), findsNothing);
        expect(find.text('SQLite lock timeout UI note'), findsNothing);
        expect(
          find.byKey(const Key('shell.inspector.deliverable.901.bodyMatch')),
          findsOneWidget,
        );

        // 3. Simulated Hub error keeps local metadata matches visible and allows retry.
        failSearch = true;
        await tester.enterText(searchField, 'SQLite lock timeout UI');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('SQLite lock timeout UI note'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rightPanel.artifactsSearchError')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.artifactsSearchRetry')),
          findsOneWidget,
        );

        failSearch = false;
        await tester.tap(
          find.byKey(const Key('shell.rightPanel.artifactsSearchRetry')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.rightPanel.artifactsSearchError')),
          findsNothing,
        );
        expect(find.text('SQLite lock timeout UI note'), findsOneWidget);
      },
    );

    testWidgets(
      'QuickSearchOverlay delegates body search, never searches in > command mode, clears on close, and shows retryable error',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        var failSearch = false;

        final allDeliverables = const [
          DeliverableView(
            reportId: 910,
            ticketId: 'T-910',
            ticketTitle: 'Auth incident',
            assignmentId: 'A-910',
            status: 'ready',
            kind: 'report',
            title: 'Postmortem Report',
            body: 'Unique body token: ERR_JWKS_STALE_KEY',
            at: 2000,
          ),
          DeliverableView(
            reportId: 911,
            ticketId: 'T-911',
            ticketTitle: 'Local title ticket',
            assignmentId: 'A-911',
            status: 'ready',
            kind: 'document',
            title: 'ERR_JWKS_STALE_KEY Runbook',
            body: 'Runbook steps',
            at: 1000,
          ),
        ];

        final fake = _ControlledDeliverableSearchTransport(
          onSearch:
              ({ticketId, project, query, limit, includeBody, reportId}) async {
                if (failSearch) {
                  throw Exception('hub timeout');
                }
                final q = query!.toLowerCase();
                return allDeliverables
                    .where(
                      (d) =>
                          (d.title ?? '').toLowerCase().contains(q) ||
                          (d.body ?? '').toLowerCase().contains(q),
                    )
                    .map((d) => d.copyWithBody(null, hasBody: true))
                    .toList();
              },
        );
        fake.currentDeliverables = allDeliverables;

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
        );
        await tester.pumpAndSettle();
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:4242',
            token: 'test-token',
          ),
        );
        await tester.pumpAndSettle();

        // Open Quick Search via Cmd+K.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();

        final input = find.byKey(const Key('shell.quickSearch.input'));

        // 1. Command mode (`>`) must never trigger Hub deliverable search.
        await tester.enterText(input, '> terminal');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(fake.deliverablesCalls.where((c) => c.query != null), isEmpty);

        // 2. Body-only keyword search appends body-matched deliverable with badge.
        await tester.enterText(input, 'ERR_JWKS_STALE_KEY');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.quickSearch.item.deliverable.911')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.quickSearch.item.deliverable.910')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('deliverable:910.bodyMatch')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.quickSearch.bodySearchCoverage')),
          findsOneWidget,
        );

        // 3. Simulated error keeps local metadata match visible and allows retry.
        failSearch = true;
        await tester.enterText(input, 'ERR_JWKS_STALE_KEY');
        await tester.enterText(input, 'ERR_JWKS_STALE_KEY ');
        await tester.enterText(input, 'Runbook');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.quickSearch.item.deliverable.911')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.quickSearch.deliverableSearchError')),
          findsOneWidget,
        );

        failSearch = false;
        await tester.tap(
          find.byKey(const Key('shell.quickSearch.deliverableSearchRetry')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.deliverableSearchError')),
          findsNothing,
        );

        // 4. Closing overlay clears remote search state immediately.
        final overlayElement = tester.element(
          find.byKey(const Key('shell.quickSearch.overlay')),
        );
        final detailBloc = BlocProvider.of<TicketDetailBloc>(overlayElement);
        expect(detailBloc.state.deliverableSearchQuery, 'Runbook');

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        expect(detailBloc.state.deliverableSearchQuery, isNull);
        expect(detailBloc.state.deliverableSearchResults, isEmpty);
        expect(detailBloc.state.searchingDeliverables, isFalse);
      },
    );
  });
}
