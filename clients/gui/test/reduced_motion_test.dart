import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/motion_preferences.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/activity_widgets.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_bubble.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/router_history_card.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';

Widget _host(
  Widget child, {
  bool disableAnimations = false,
  bool dark = false,
}) {
  final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
  final fTheme = dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme;
  return MaterialApp(
    theme: ThemeData(
      brightness: dark ? Brightness.dark : Brightness.light,
      extensions: [tokens],
    ),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: AppTheme(
        data: fTheme,
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 640, child: child),
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('shouldRunRepeatingMotion', () {
    testWidgets('returns false under test binding by default', (tester) async {
      bool? result;
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (context) {
              result = shouldRunRepeatingMotion(context);
              return const SizedBox.shrink();
            },
          ),
          disableAnimations: false,
        ),
      );
      expect(result, isFalse);
    });

    testWidgets(
      'reflects MediaQueryData.disableAnimations when test override is enabled',
      (tester) async {
        debugAllowRepeatingMotionInTests = true;
        addTearDown(() => debugAllowRepeatingMotionInTests = false);

        bool? result;
        await tester.pumpWidget(
          _host(
            Builder(
              builder: (context) {
                result = shouldRunRepeatingMotion(context);
                return const SizedBox.shrink();
              },
            ),
            disableAnimations: false,
          ),
        );
        expect(result, isTrue);

        await tester.pumpWidget(
          _host(
            Builder(
              builder: (context) {
                result = shouldRunRepeatingMotion(context);
                return const SizedBox.shrink();
              },
            ),
            disableAnimations: true,
          ),
        );
        expect(result, isFalse);
      },
    );
  });

  group('Shimmer reduced motion', () {
    testWidgets(
      'does not schedule repeating ticks and omits ShaderMask when disableAnimations is true',
      (tester) async {
        debugAllowRepeatingMotionInTests = true;
        addTearDown(() => debugAllowRepeatingMotionInTests = false);

        await tester.pumpWidget(
          _host(
            const Shimmer(
              child: Row(
                children: [
                  Icon(LucideIcons.clock, size: 12),
                  SizedBox(width: 8),
                  Text('Agent 正在运行…'),
                ],
              ),
            ),
            disableAnimations: true,
          ),
        );

        // No repeating animation ticks are scheduled; pumpAndSettle completes.
        await tester.pumpAndSettle();
        expect(tester.binding.hasScheduledFrame, isFalse);

        expect(find.byType(Shimmer), findsOneWidget);
        expect(find.byType(ShaderMask), findsNothing);
        expect(
          find.descendant(
            of: find.byType(Shimmer),
            matching: find.byType(AnimatedBuilder),
          ),
          findsNothing,
        );
        // Shimmer child content remains visible and readable.
        expect(find.text('Agent 正在运行…'), findsOneWidget);
        expect(find.byIcon(LucideIcons.clock), findsOneWidget);
      },
    );

    testWidgets(
      'toggling MediaQueryData.disableAnimations from false to true stops _sweep cleanly without disposal errors',
      (tester) async {
        debugAllowRepeatingMotionInTests = true;
        addTearDown(() => debugAllowRepeatingMotionInTests = false);

        await tester.pumpWidget(
          _host(
            const Shimmer(phase: 0.25, child: Text('Streaming step')),
            disableAnimations: false,
          ),
        );
        await tester.pump(const Duration(milliseconds: 32));

        expect(find.byType(ShaderMask), findsOneWidget);
        expect(tester.binding.hasScheduledFrame, isTrue);

        // Toggle reduced motion on at runtime.
        await tester.pumpWidget(
          _host(
            const Shimmer(phase: 0.25, child: Text('Streaming step')),
            disableAnimations: true,
          ),
        );
        await tester.pump();

        expect(find.byType(ShaderMask), findsNothing);
        expect(
          find.descendant(
            of: find.byType(Shimmer),
            matching: find.byType(AnimatedBuilder),
          ),
          findsNothing,
        );
        expect(find.text('Streaming step'), findsOneWidget);
        expect(tester.binding.hasScheduledFrame, isFalse);
        await tester.pumpAndSettle();

        // Dispose cleanly after runtime toggle.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('RouterHistoryCard reduced motion', () {
    RouterHistoryCard buildCard({
      required RouterChatEntry item,
      TicketBoardState board = const TicketBoardState(),
    }) {
      return RouterHistoryCard(
        item: item,
        conn: const HubConnectionState(),
        gov: const GovernanceState(),
        board: board,
        session: const MainSessionState(),
      );
    }

    testWidgets(
      'renders working turn via ConversationBubble without scheduling repeating motion under disableAnimations: true',
      (tester) async {
        debugAllowRepeatingMotionInTests = true;
        addTearDown(() => debugAllowRepeatingMotionInTests = false);

        const item = RouterChatEntry(
          requestId: 'req-working-1',
          text: 'Run tests',
          disposition: 'created',
          ticketId: 'T-1',
        );
        const board = TicketBoardState(
          tickets: [
            TicketSummary(
              id: 'T-1',
              shortName: 't-1',
              title: 'Run tests',
              phase: TicketPhase.working,
            ),
          ],
        );

        await tester.pumpWidget(
          _host(buildCard(item: item, board: board), disableAnimations: true),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.byType(ConversationBubble), findsNWidgets(2));
        expect(find.byType(ShaderMask), findsNothing);
      },
    );

    testWidgets(
      'renders routing turn via ConversationBubble without scheduling repeating motion under disableAnimations: true',
      (tester) async {
        debugAllowRepeatingMotionInTests = true;
        addTearDown(() => debugAllowRepeatingMotionInTests = false);

        const item = RouterChatEntry(
          requestId: 'req-routing-1',
          text: 'Route this ask',
          disposition: 'pending',
        );

        await tester.pumpWidget(
          _host(buildCard(item: item), disableAnimations: true),
        );
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.byType(ConversationBubble), findsNWidgets(2));
        expect(find.byType(ShaderMask), findsNothing);
      },
    );

    testWidgets(
      'renders settled turn cleanly via ConversationBubble under disableAnimations: true',
      (tester) async {
        debugAllowRepeatingMotionInTests = true;
        addTearDown(() => debugAllowRepeatingMotionInTests = false);

        const item = RouterChatEntry(
          requestId: 'req-settled-1',
          text: 'Completed ask',
          disposition: 'created',
          ticketId: 'T-2',
          replyPreview: 'Done.',
        );
        const board = TicketBoardState(
          tickets: [
            TicketSummary(
              id: 'T-2',
              shortName: 't-2',
              title: 'Completed ask',
              phase: TicketPhase.ended,
            ),
          ],
        );

        await tester.pumpWidget(
          _host(buildCard(item: item, board: board), disableAnimations: true),
        );
        await tester.pumpAndSettle();

        expect(tester.binding.hasScheduledFrame, isFalse);
        expect(find.byType(ConversationBubble), findsNWidgets(2));
        expect(find.text('Done.'), findsOneWidget);
      },
    );

    testWidgets(
      'toggling MediaQueryData.disableAnimations from false to true stops shimmer cleanly without disposal errors',
      (tester) async {
        debugAllowRepeatingMotionInTests = true;
        addTearDown(() => debugAllowRepeatingMotionInTests = false);

        const item = RouterChatEntry(
          requestId: 'req-toggle-1',
          text: 'Investigate build',
          disposition: 'created',
          ticketId: 'T-3',
        );
        const board = TicketBoardState(
          tickets: [
            TicketSummary(
              id: 'T-3',
              shortName: 't-3',
              title: 'Investigate build',
              phase: TicketPhase.working,
            ),
          ],
        );

        await tester.pumpWidget(
          _host(buildCard(item: item, board: board), disableAnimations: false),
        );
        await tester.pump(const Duration(milliseconds: 200));

        // While disableAnimations is false, live progress shimmer is actively
        // running and advancing its sweep animation.
        expect(find.byType(Shimmer), findsOneWidget);
        expect(find.byType(ShaderMask), findsOneWidget);
        final shimmerBuilderFinder = find.descendant(
          of: find.byType(Shimmer),
          matching: find.byType(AnimatedBuilder),
        );
        expect(shimmerBuilderFinder, findsOneWidget);
        final sweep =
            tester.widget<AnimatedBuilder>(shimmerBuilderFinder).listenable
                as AnimationController;
        expect(sweep.isAnimating, isTrue);
        final sweepValueA = sweep.value;
        await tester.pump(const Duration(milliseconds: 250));
        expect(sweep.isAnimating, isTrue);
        expect(sweep.value, isNot(equals(sweepValueA)));

        // Toggle reduced motion on at runtime.
        await tester.pumpWidget(
          _host(buildCard(item: item, board: board), disableAnimations: true),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(sweep.isAnimating, isFalse);
        expect(find.byType(Shimmer), findsOneWidget);
        expect(find.byType(ShaderMask), findsNothing);
        expect(shimmerBuilderFinder, findsNothing);

        // Dispose cleanly after runtime toggle.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
