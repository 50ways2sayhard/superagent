import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/decisions_stage.dart';
import 'package:superagent_gui/features/insights/ui/memory_editor_dialog.dart';
import 'package:superagent_gui/features/insights/ui/observability_stage.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

Future<S> _until<S>(
  BlocBase<S> bloc,
  bool Function(S) predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  if (predicate(bloc.state)) return bloc.state;
  return bloc.stream.firstWhere(predicate).timeout(timeout);
}

List<String> _insightsRpcCalls(FakeTransport transport) {
  return transport.calls.where((c) {
    return c == 'memories' ||
        c.startsWith('memories/detail:') ||
        c == 'decision-log' ||
        c == 'usage' ||
        c == 'debug/doctor' ||
        c.startsWith('debug/queues:') ||
        c.startsWith('debug/journal:');
  }).toList();
}

void main() {
  group('MemoryEntryView.fromJson hasContent compatibility', () {
    test('reads explicit hasContent from slim Hub payload', () {
      final slimWithBody = MemoryEntryView.fromJson(const {
        'id': 1,
        'horizon': 'long',
        'scopeKind': 'global',
        'trust': 'confirmed',
        'key': 'verify.device',
        'abstract': 'Use physical device',
        'hasContent': true,
      });
      expect(slimWithBody.content, isNull);
      expect(slimWithBody.hasContent, isTrue);

      final slimNoBody = MemoryEntryView.fromJson(const {
        'id': 2,
        'horizon': 'long',
        'scopeKind': 'global',
        'trust': 'confirmed',
        'key': 'git.push_policy',
        'abstract': 'No force push',
        'hasContent': false,
      });
      expect(slimNoBody.content, isNull);
      expect(slimNoBody.hasContent, isFalse);
    });

    test(
      'falls back to content.isNotEmpty for older Hubs omitting hasContent',
      () {
        final legacyWithBody = MemoryEntryView.fromJson(const {
          'id': 3,
          'horizon': 'long',
          'scopeKind': 'global',
          'trust': 'confirmed',
          'key': 'verify.device',
          'abstract': 'Use physical device',
          'content': 'UDID=1234',
        });
        expect(legacyWithBody.content, 'UDID=1234');
        expect(legacyWithBody.hasContent, isTrue);

        final legacyNoBody = MemoryEntryView.fromJson(const {
          'id': 4,
          'horizon': 'long',
          'scopeKind': 'global',
          'trust': 'confirmed',
          'key': 'git.push_policy',
          'abstract': 'No force push',
        });
        expect(legacyNoBody.content, isNull);
        expect(legacyNoBody.hasContent, isFalse);
      },
    );
  });

  group('InsightsBloc staged loading & hub.changed', () {
    test('admin connect and reconnect on Workbench fires exactly 1 slim pending-promotions RPC and 0 eager debug/decision/usage RPCs', () async {
      final transport = FakeTransport()
        ..currentMemories = [
          const MemoryEntryView(
            id: 10,
            horizon: 'short',
            scopeKind: 'plan',
            scopeId: '5',
            trust: 'note',
            key: 'verify.device',
            abstractText: 'iPhone 16',
            content: 'Full 4KB verification body',
            promotionProposal: MemoryPromotionProposal(
              targetScopeKind: 'project',
              targetScopeId: 'acme/ios',
              key: 'verify.device',
              abstractText: 'Use iPhone 16',
            ),
          ),
          const MemoryEntryView(
            id: 11,
            horizon: 'long',
            scopeKind: 'global',
            trust: 'confirmed',
            key: 'git.push_policy',
            abstractText: 'No force push',
            content: 'Another body that should not be sent on connect',
          ),
        ];

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final insights = InsightsBloc(
        connection: conn,
        searchDebounce: Duration.zero,
      );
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
      final connected = await _until(
        insights,
        (s) => s.hasLoaded && !s.isLoading,
      );

      expect(_insightsRpcCalls(transport), ['memories']);
      expect(transport.memoryRequests.length, 1);
      expect(transport.memoryRequests.single.pendingPromotionOnly, isTrue);
      expect(transport.memoryRequests.single.includeContent, isFalse);
      expect(connected.pendingPromotionCount, 1);
      expect(connected.memories.single.id, 10);
      expect(connected.memories.single.content, isNull);
      expect(connected.memories.single.hasContent, isTrue);

      // Reconnect: still exactly 1 slim pending-promotions RPC
      transport.calls.clear();
      transport.memoryRequests.clear();
      conn.add(const ConnectionDisconnected());
      await _until(insights, (s) => !s.hasLoaded);
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:7788',
          token: 'tok-alice',
        ),
      );
      await _until(insights, (s) => s.hasLoaded && !s.isLoading);

      expect(_insightsRpcCalls(transport), ['memories']);
      expect(transport.memoryRequests.length, 1);
      expect(transport.memoryRequests.single.pendingPromotionOnly, isTrue);
      expect(transport.memoryRequests.single.includeContent, isFalse);
    });

    test('hub.changed(memory/question) off DecisionsStage refreshes only pending promotions and marks DecisionsStage stale for next visit', () async {
      final transport = FakeTransport()
        ..currentMemories = [
          const MemoryEntryView(
            id: 21,
            horizon: 'long',
            scopeKind: 'global',
            trust: 'confirmed',
            key: 'git.push_policy',
            abstractText: 'Initial rule',
            content: 'Initial body',
          ),
        ];

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final insights = InsightsBloc(
        connection: conn,
        searchDebounce: Duration.zero,
      );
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
      await _until(insights, (s) => s.hasLoaded && !s.isLoading);

      // Visit DecisionsStage once -> loads decisionLog + slim memories
      transport.calls.clear();
      transport.memoryRequests.clear();
      insights.add(const InsightsDecisionsStageActivated());
      await _until(
        insights,
        (s) => s.hasDecisionsLoaded && !s.isDecisionsLoading,
      );
      expect(transport.calls, contains('decision-log'));
      expect(transport.memoryRequests.single.includeArchived, isTrue);
      expect(transport.memoryRequests.single.includeContent, isFalse);
      expect(insights.state.memories.single.content, isNull);
      expect(insights.state.memories.single.hasContent, isTrue);

      // Leave DecisionsStage -> remote change arrives off-screen
      insights.add(const InsightsDecisionsStageDeactivated());
      transport.calls.clear();
      transport.memoryRequests.clear();
      transport.currentMemories = [
        ...transport.currentMemories,
        const MemoryEntryView(
          id: 22,
          horizon: 'short',
          scopeKind: 'plan',
          scopeId: '9',
          trust: 'note',
          key: 'verify.device',
          abstractText: 'Pending promotion',
          promotionProposal: MemoryPromotionProposal(
            targetScopeKind: 'global',
            targetScopeId: '',
            key: 'verify.device',
            abstractText: 'Promote me',
          ),
        ),
      ];
      transport.emitHubChange('memory', memoryId: 22);
      await _until(insights, (s) => s.pendingPromotionCount == 1);

      // Only pending promotions were fetched; decision-log was NOT fetched
      expect(_insightsRpcCalls(transport), ['memories']);
      expect(transport.memoryRequests.single.pendingPromotionOnly, isTrue);
      expect(transport.memoryRequests.single.includeContent, isFalse);

      // Re-entering DecisionsStage triggers full reload because it was marked stale
      transport.calls.clear();
      transport.memoryRequests.clear();
      insights.add(const InsightsDecisionsStageActivated());
      await _until(
        insights,
        (s) => !s.isDecisionsLoading && s.memories.length == 2,
      );
      expect(transport.calls, contains('decision-log'));
      expect(transport.memoryRequests.single.includeArchived, isTrue);
      expect(transport.memoryRequests.single.includeContent, isFalse);

      // While DecisionsStage IS active, hub.changed(question) refreshes decisionLog + slim memories
      transport.calls.clear();
      transport.memoryRequests.clear();
      transport.currentMemories = [
        ...transport.currentMemories,
        const MemoryEntryView(
          id: 23,
          horizon: 'long',
          scopeKind: 'global',
          trust: 'confirmed',
          key: 'workflow.review',
          abstractText: 'Always review',
        ),
      ];
      transport.emitHubChange('question');
      await _until(insights, (s) => s.memories.length == 3);
      expect(transport.calls, contains('decision-log'));
      expect(transport.memoryRequests.single.includeArchived, isTrue);
      expect(transport.memoryRequests.single.includeContent, isFalse);
    });
  });

  group('DecisionsStage slim cards, detail hydration, editor, and search', () {
    testWidgets(
      'expands slim card once via memories/detail, hydrates editor before enabling save, and searches content via Hub query',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final detailCompleter = Completer<void>();
        var holdNextDetail = false;
        final transport = FakeTransport()
          ..currentMemories = [
            const MemoryEntryView(
              id: 101,
              horizon: 'long',
              scopeKind: 'project',
              scopeId: 'acme/ios',
              trust: 'confirmed',
              key: 'verify.device',
              abstractText: 'Use physical iPhone 16',
              content: 'Secret UDID=00008140-XYZ detailed verification steps',
            ),
            const MemoryEntryView(
              id: 102,
              horizon: 'long',
              scopeKind: 'global',
              trust: 'confirmed',
              key: 'git.push_policy',
              abstractText: 'No force push',
            ),
          ]
          ..onMemoryDetailRequest = (id) async {
            if (holdNextDetail) {
              holdNextDetail = false;
              await detailCompleter.future;
            }
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(
          connection: conn,
          searchDebounce: Duration.zero,
        );
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await insights.close();
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(insights, (s) => s.hasLoaded && !s.isLoading);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: insights),
            ],
            child: MaterialApp(
              builder: (context, child) =>
                  AppTheme(data: systemCjkLightDesktopTheme, child: child!),
              home: Scaffold(
                body: BlocBuilder<InsightsBloc, InsightsState>(
                  builder: (context, state) => DecisionsStage(
                    conn: conn.state,
                    gov: gov.state,
                    insights: state,
                    scrollController: scrollController,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Both slim cards render; only #101 (hasContent: true) has disclosure toggle
        expect(find.text('Use physical iPhone 16'), findsOneWidget);
        expect(find.text('No force push'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.memories.contentToggle.101')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.memories.contentToggle.102')),
          findsNothing,
        );
        expect(transport.calls, isNot(contains('memories/detail:101')));

        // 1. Expand #101 -> fetches memories/detail:101 once and displays full body
        await tester.tap(
          find.byKey(const Key('shell.memories.contentToggle.101')),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('Secret UDID=00008140-XYZ detailed verification steps'),
          findsOneWidget,
        );
        expect(
          transport.calls.where((c) => c == 'memories/detail:101').length,
          1,
        );

        // Collapse and re-expand -> cached, no second RPC
        await tester.tap(
          find.byKey(const Key('shell.memories.contentToggle.101')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.memories.contentToggle.101')),
        );
        await tester.pumpAndSettle();
        expect(
          transport.calls.where((c) => c == 'memories/detail:101').length,
          1,
        );

        // 2. Free-text search inside content via Hub query + local qualifiers
        transport.memoryRequests.clear();
        await tester.enterText(
          find.byKey(const Key('shell.memories.searchField')),
          'scope:project 00008140-XYZ',
        );
        await tester.pumpAndSettle();
        expect(
          transport.memoryRequests.any(
            (r) => r.query == '00008140-XYZ' && !r.includeContent,
          ),
          isTrue,
        );
        expect(find.text('Use physical iPhone 16'), findsOneWidget);
        expect(find.text('No force push'), findsNothing);

        // Wrong qualifier hides the match even though Hub query matched content
        await tester.enterText(
          find.byKey(const Key('shell.memories.searchField')),
          'scope:global 00008140-XYZ',
        );
        await tester.pumpAndSettle();
        expect(find.text('Use physical iPhone 16'), findsNothing);

        // Clear search
        await tester.enterText(
          find.byKey(const Key('shell.memories.searchField')),
          '',
        );
        await tester.pumpAndSettle();

        // 3. Invalidate cache via hub.changed, then open editor while detail is in flight
        transport.emitHubChange('memory', memoryId: 101);
        await _until(insights, (s) => !s.memoryDetailCache.containsKey(101));
        await tester.pumpAndSettle();

        holdNextDetail = true;
        await tester.tap(find.byKey(const Key('shell.memories.edit.101')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // While hydrating, Save button is disabled so body cannot be overwritten with empty text
        final saveBtnLoading = tester.widget<SaButton>(
          find.byKey(const Key('shell.memories.saveButton')),
        );
        expect(saveBtnLoading.onPressed, isNull);

        // Complete hydration -> Save button becomes enabled and content field is populated
        detailCompleter.complete();
        await tester.pumpAndSettle();
        final saveBtnReady = tester.widget<SaButton>(
          find.byKey(const Key('shell.memories.saveButton')),
        );
        expect(saveBtnReady.onPressed, isNotNull);
        expect(
          find.text('Secret UDID=00008140-XYZ detailed verification steps'),
          findsAtLeastNWidgets(1),
        );

        await tester.tap(find.byKey(const Key('shell.memories.cancelButton')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'memory editor shows retry on detail error, stays clean after hydration, and marks dirty only on content edits',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var failNextDetail = true;
        const hydratedBody = 'Hydrated exception details for UDID-99';
        final transport = FakeTransport()
          ..currentMemories = [
            const MemoryEntryView(
              id: 201,
              horizon: 'long',
              scopeKind: 'global',
              trust: 'confirmed',
              key: 'verify.device',
              abstractText: 'Use physical device',
              content: hydratedBody,
            ),
          ]
          ..onMemoryDetailRequest = (id) async {
            if (failNextDetail) {
              failNextDetail = false;
              throw const SuperAgentApiException(503, 'detail unavailable');
            }
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final insights = InsightsBloc(
          connection: conn,
          searchDebounce: Duration.zero,
        );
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
        await _until(insights, (s) => s.hasLoaded && !s.isLoading);

        const slimMemory = MemoryEntryView(
          id: 201,
          horizon: 'long',
          scopeKind: 'global',
          trust: 'confirmed',
          key: 'verify.device',
          abstractText: 'Use physical device',
          hasContent: true,
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: insights),
            ],
            child: MaterialApp(
              theme: ThemeData.light().copyWith(
                extensions: const [AppVisualTokens.light],
              ),
              builder: (context, child) =>
                  AppTheme(data: systemCjkLightDesktopTheme, child: child!),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: SaButton.custom(
                      key: const Key('open.slimMemoryEditor'),
                      onPressed: () => showMemoryEditorDialog(
                        ctx,
                        memory: slimMemory,
                        projects: const [],
                        roles: const [],
                        profiles: const [],
                      ),
                      child: const Text('编辑'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Open editor -> first detail fetch fails: error + retry shown, save & content disabled, not dirty
        await tester.tap(find.byKey(const Key('open.slimMemoryEditor')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.detailError')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.memories.retryDetailButton')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<SaButton>(
                find.byKey(const Key('shell.memories.saveButton')),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<SaTextField>(
                find.byKey(const Key('shell.memories.contentField')),
              )
              .enabled,
          isFalse,
        );
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsNothing,
        );

        // 2) Tap retry -> hydration succeeds, content populated & enabled, save enabled, STILL clean (not dirty)
        await tester.tap(
          find.byKey(const Key('shell.memories.retryDetailButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.detailError')),
          findsNothing,
        );
        expect(find.text(hydratedBody), findsOneWidget);
        expect(
          tester
              .widget<SaTextField>(
                find.byKey(const Key('shell.memories.contentField')),
              )
              .enabled,
          isTrue,
        );
        expect(
          tester
              .widget<SaButton>(
                find.byKey(const Key('shell.memories.saveButton')),
              )
              .onPressed,
          isNotNull,
        );
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsNothing,
        );

        // 3) Edit hydrated content -> marks dialog dirty and prompts before discard
        await tester.enterText(
          find.byKey(const Key('shell.memories.contentField')),
          '$hydratedBody (edited)',
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.memories.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );

        // 4) Revert content back to hydrated body -> clears dirty and closes without confirm dialog
        await tester.enterText(
          find.byKey(const Key('shell.memories.contentField')),
          hydratedBody,
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('shell.memories.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsNothing,
        );
      },
    );
  });

  group('ObservabilityStage per-tab staged loading', () {
    testWidgets(
      'loads usage on overview, debug/doctor on health, and debug/queues + debug/journal on diagnostics',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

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

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(insights, (s) => s.hasLoaded && !s.isLoading);
        expect(_insightsRpcCalls(transport), ['memories']);

        transport.calls.clear();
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

        // Overview tab: only usage loaded
        expect(_insightsRpcCalls(transport), ['usage']);

        // Switch to Health tab: debug/doctor loaded
        transport.calls.clear();
        await tester.tap(
          find.byKey(const Key('shell.observability.tab.health')),
        );
        await tester.pumpAndSettle();
        expect(_insightsRpcCalls(transport), ['debug/doctor']);

        // Switch to Diagnostics tab: debug/queues + debug/journal loaded
        transport.calls.clear();
        await tester.tap(
          find.byKey(const Key('shell.observability.tab.diagnostics')),
        );
        await tester.pumpAndSettle();
        expect(
          _insightsRpcCalls(transport),
          unorderedEquals(['debug/queues:all:all', 'debug/journal:']),
        );
      },
    );
  });
}
