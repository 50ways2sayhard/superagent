import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/widgets/status_indicators.dart';
import 'package:superagent_gui/features/tickets/ui/shared/ticket_list_tile.dart';

void main() {
  Widget wrap(Widget child, {bool dark = false}) {
    final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
    final fTheme = dark
        ? systemCjkDarkDesktopTheme
        : systemCjkLightDesktopTheme;
    return MaterialApp(
      theme: ThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        extensions: [tokens],
      ),
      home: AppTheme(
        data: fTheme,
        child: Scaffold(body: Center(child: child)),
      ),
    );
  }

  group('statusToneColors & statusToneIcon', () {
    test('maps every StatusTone onto Light and Dark AppVisualTokens', () {
      for (final tokens in [AppVisualTokens.light, AppVisualTokens.dark]) {
        expect(statusToneColors(StatusTone.live, tokens), (
          color: tokens.statusLive,
          text: tokens.statusLive,
        ));
        expect(statusToneColors(StatusTone.attention, tokens), (
          color: tokens.statusAttention,
          text: tokens.dangerText,
        ));
        expect(statusToneColors(StatusTone.warning, tokens), (
          color: tokens.statusWarning,
          text: tokens.statusWarning,
        ));
        expect(statusToneColors(StatusTone.success, tokens), (
          color: tokens.statusSuccess,
          text: tokens.statusSuccess,
        ));
        expect(statusToneColors(StatusTone.muted, tokens), (
          color: tokens.textTertiary,
          text: tokens.textTertiary,
        ));
      }
    });

    test('maps every StatusTone to uniform circular Lucide glyphs', () {
      expect(statusToneIcon(StatusTone.live), LucideIcons.circleDot);
      expect(statusToneIcon(StatusTone.attention), LucideIcons.circleAlert);
      expect(statusToneIcon(StatusTone.warning), LucideIcons.clock);
      expect(statusToneIcon(StatusTone.success), LucideIcons.circleCheck);
      expect(statusToneIcon(StatusTone.muted), LucideIcons.circleDashed);

      expect(
        statusToneIcon(StatusTone.live, live: true),
        LucideIcons.circleDot,
      );
      expect(
        statusToneIcon(StatusTone.attention, live: true),
        LucideIcons.circleAlert,
      );
      expect(statusToneIcon(StatusTone.warning, live: true), LucideIcons.clock);
      expect(
        statusToneIcon(StatusTone.success, live: true),
        LucideIcons.circleCheck,
      );
      expect(
        statusToneIcon(StatusTone.muted, live: true),
        LucideIcons.circleDashed,
      );
    });
  });

  group('planStatusIcon & ticketStatusIcon', () {
    test(
      'uses circleDashedCheck for pendingAcceptance and suppresses overrides',
      () {
        expect(
          planStatusIcon(PlanStatus.pendingAcceptance),
          LucideIcons.circleDashedCheck,
        );
        expect(planStatusIcon(PlanStatus.pendingReview), isNull);
        expect(
          planStatusIcon(PlanStatus.pendingAcceptance, isSnoozed: true),
          isNull,
        );
        expect(
          planStatusIcon(PlanStatus.pendingAcceptance, muted: true),
          isNull,
        );
        expect(
          planStatusIcon(PlanStatus.pendingAcceptance, forceAttention: true),
          isNull,
        );
        expect(
          planStatusIcon(PlanStatus.pendingAcceptance, needsAttentionCount: 1),
          isNull,
        );

        const acceptPlan = PlanSummary(
          id: 3,
          slug: 'accept-plan',
          title: 'Accept Plan',
          status: PlanStatus.pendingAcceptance,
        );
        expect(
          planSummaryStatusIcon(acceptPlan),
          LucideIcons.circleDashedCheck,
        );
        expect(planSummaryStatusIcon(acceptPlan, muted: true), isNull);

        expect(
          ticketPhaseStatusIcon(TicketPhase.personReview),
          LucideIcons.circleDashedCheck,
        );
        expect(ticketPhaseStatusIcon(TicketPhase.personAnswer), isNull);
        expect(ticketPhaseStatusIcon(TicketPhase.working), isNull);

        const reviewTicket = TicketSummary(
          id: 'T-2',
          shortName: 't-2',
          title: 'Review Ticket',
          phase: TicketPhase.personReview,
        );
        expect(ticketStatusIcon(reviewTicket), LucideIcons.circleDashedCheck);
      },
    );
  });

  group('planStatusTone & planSummaryStatusTone', () {
    test('maps every PlanStatus and precedence overrides accurately', () {
      expect(planStatusTone(PlanStatus.needsAttention), StatusTone.attention);
      expect(planStatusTone(PlanStatus.pendingAcceptance), StatusTone.warning);
      expect(planStatusTone(PlanStatus.pendingReview), StatusTone.warning);
      expect(planStatusTone(PlanStatus.executing), StatusTone.live);
      expect(planStatusTone(PlanStatus.completed), StatusTone.success);
      expect(planStatusTone(PlanStatus.drafting), StatusTone.muted);
      expect(planStatusTone(PlanStatus.cancelled), StatusTone.muted);
      expect(planStatusTone(PlanStatus.archived), StatusTone.muted);
      expect(planStatusTone(PlanStatus.unknown), StatusTone.muted);

      // Precedence: muted/isSnoozed > forceAttention/needsAttentionCount > status.
      expect(
        planStatusTone(
          PlanStatus.needsAttention,
          isSnoozed: true,
          forceAttention: true,
          needsAttentionCount: 2,
        ),
        StatusTone.muted,
      );
      expect(
        planStatusTone(PlanStatus.executing, muted: true, forceAttention: true),
        StatusTone.muted,
      );
      expect(
        planStatusTone(PlanStatus.executing, forceAttention: true),
        StatusTone.attention,
      );
      expect(
        planStatusTone(PlanStatus.executing, needsAttentionCount: 1),
        StatusTone.attention,
      );

      final futureSnooze =
          DateTime.now().millisecondsSinceEpoch + 60 * 60 * 1000;
      const executingPlan = PlanSummary(
        id: 1,
        slug: 'exec-plan',
        title: 'Executing Plan',
        status: PlanStatus.executing,
        needsAttentionCount: 1,
      );
      expect(planSummaryStatusTone(executingPlan), StatusTone.attention);
      expect(
        planSummaryStatusTone(executingPlan, muted: true),
        StatusTone.muted,
      );

      final snoozedPlan = PlanSummary(
        id: 2,
        slug: 'snoozed-plan',
        title: 'Snoozed Plan',
        status: PlanStatus.needsAttention,
        snoozedUntil: futureSnooze,
      );
      expect(planSummaryStatusTone(snoozedPlan), StatusTone.muted);
    });
  });

  group('ticketStatusTone & ticketPhaseStatusTone', () {
    TicketSummary ticket(TicketPhase phase, {String? statusReason}) =>
        TicketSummary(
          id: 'T-1',
          shortName: 't-1',
          title: 'Ticket',
          phase: phase,
          statusReason: statusReason,
        );

    test('maps TicketSummary phases and backlog guards onto StatusTone', () {
      expect(
        ticketStatusTone(ticket(TicketPhase.personReview)),
        StatusTone.attention,
      );
      expect(
        ticketStatusTone(ticket(TicketPhase.personFailed)),
        StatusTone.attention,
      );
      expect(
        ticketStatusTone(ticket(TicketPhase.personAnswer)),
        StatusTone.attention,
      );
      expect(
        ticketStatusTone(ticket(TicketPhase.personBlocked)),
        StatusTone.attention,
      );
      expect(ticketStatusTone(ticket(TicketPhase.working)), StatusTone.live);
      expect(
        ticketStatusTone(ticket(TicketPhase.workingQueued)),
        StatusTone.warning,
      );
      expect(
        ticketStatusTone(
          ticket(TicketPhase.workingQueued, statusReason: 'backlog'),
        ),
        StatusTone.muted,
      );
      expect(ticketStatusTone(ticket(TicketPhase.ended)), StatusTone.success);
      expect(ticketStatusTone(ticket(TicketPhase.archived)), StatusTone.muted);
      expect(ticketStatusTone(ticket(TicketPhase.idle)), StatusTone.muted);

      // Direct ticketPhaseStatusTone helper for summary-less cards.
      expect(
        ticketPhaseStatusTone(TicketPhase.personReview),
        StatusTone.attention,
      );
      expect(ticketPhaseStatusTone(TicketPhase.working), StatusTone.live);
      expect(
        ticketPhaseStatusTone(TicketPhase.workingQueued, isBacklog: true),
        StatusTone.muted,
      );
    });
  });

  group('activityStatusTone', () {
    TicketActivity activity({String kind = 'tool', String? status}) =>
        TicketActivity(
          id: 1,
          assignmentId: 'A-1',
          kind: kind,
          text: kind == 'tool' ? 'Read' : 'step',
          meta: status == null ? null : ActivityMeta(status: status),
          at: 1000,
        );

    test(
      'maps worker tool, thinking, ok, and error states onto StatusTone',
      () {
        expect(
          activityStatusTone(activity(status: 'running'), live: true),
          StatusTone.live,
        );
        expect(
          activityStatusTone(activity(status: 'running'), live: false),
          StatusTone.muted,
        );
        expect(
          activityStatusTone(activity(kind: 'thinking'), live: true),
          StatusTone.live,
        );
        expect(
          activityStatusTone(activity(kind: 'thinking'), live: false),
          StatusTone.muted,
        );
        expect(
          activityStatusTone(activity(status: 'ok'), live: true),
          StatusTone.success,
        );
        expect(
          activityStatusTone(activity(status: 'error'), live: true),
          StatusTone.attention,
        );
        expect(
          activityStatusTone(activity(kind: 'text'), live: true),
          StatusTone.muted,
        );
      },
    );
  });

  group('Shared Status Indicator Widgets', () {
    testWidgets(
      'StatusIcon renders circleDot ripple when live and tone glyph when static',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                StatusIcon(
                  tone: StatusTone.live,
                  live: true,
                  size: 13.5,
                  slotSize: 16,
                  iconKey: Key('icon.live'),
                ),
                StatusIcon(
                  tone: StatusTone.attention,
                  size: 14,
                  iconKey: Key('icon.attention'),
                ),
                StatusIcon(
                  tone: StatusTone.muted,
                  size: 12,
                  colorOverride: Colors.amber,
                  iconOverride: LucideIcons.archive,
                  iconKey: Key('icon.override'),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        final liveIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('icon.live')),
            matching: find.byType(Icon),
          ),
        );
        expect(liveIcon.icon, LucideIcons.circleDot);
        expect(liveIcon.color, AppVisualTokens.light.statusLive);
        expect(liveIcon.size, 13.5);
        expect(
          tester.getSize(
            find.byWidgetPredicate(
              (w) => w is StatusIcon && w.iconKey == const Key('icon.live'),
            ),
          ),
          const Size(16, 16),
        );

        final attentionIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('icon.attention')),
            matching: find.byType(Icon),
          ),
        );
        expect(attentionIcon.icon, LucideIcons.circleAlert);
        expect(attentionIcon.color, AppVisualTokens.light.statusAttention);
        expect(
          tester.getSize(find.byKey(const Key('icon.attention'))),
          const Size(14, 14),
        );

        final overrideIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('icon.override')),
            matching: find.byType(Icon),
          ),
        );
        expect(overrideIcon.icon, LucideIcons.archive);
        expect(overrideIcon.color, Colors.amber);

        expect(
          const StatusIcon(tone: StatusTone.live, live: true).animatesRipple,
          isTrue,
        );
        expect(
          const StatusIcon(tone: StatusTone.live, live: false).animatesRipple,
          isFalse,
        );
        for (final nonLiveTone in [
          StatusTone.attention,
          StatusTone.warning,
          StatusTone.success,
          StatusTone.muted,
        ]) {
          expect(
            StatusIcon(tone: nonLiveTone, live: true).animatesRipple,
            isFalse,
          );
        }
      },
    );

    testWidgets(
      'StatusDot renders distinct tone shapes, optional border, override, and semantics',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            wrap(
              const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  StatusDot(
                    tone: StatusTone.success,
                    size: 8,
                    dotKey: Key('dot.success'),
                  ),
                  StatusDot(
                    tone: StatusTone.live,
                    size: 8,
                    dotKey: Key('dot.live'),
                  ),
                  StatusDot(
                    tone: StatusTone.attention,
                    size: 6,
                    dotKey: Key('dot.static'),
                    semanticLabel: '2 项待你决定',
                  ),
                  StatusDot(
                    tone: StatusTone.warning,
                    size: 7,
                    dotKey: Key('dot.warning'),
                  ),
                  StatusDot(
                    tone: StatusTone.muted,
                    size: 8,
                    colorOverride: Colors.amber,
                    border: BorderSide(color: Colors.white, width: 1.5),
                    dotKey: Key('dot.override'),
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();

          StatusDotPainter painterFor(Key key) {
            final paint = tester.widget<CustomPaint>(
              find.descendant(
                of: find.byKey(key),
                matching: find.byType(CustomPaint),
              ),
            );
            return paint.painter! as StatusDotPainter;
          }

          expect(
            tester.getSize(find.byKey(const Key('dot.static'))),
            const Size(6, 6),
          );

          final successPainter = painterFor(const Key('dot.success'));
          final livePainter = painterFor(const Key('dot.live'));
          final attentionPainter = painterFor(const Key('dot.static'));
          final warningPainter = painterFor(const Key('dot.warning'));
          final overridePainter = painterFor(const Key('dot.override'));

          expect(successPainter.shape, StatusDotShape.circle);
          expect(livePainter.shape, StatusDotShape.circle);
          expect(attentionPainter.shape, StatusDotShape.diamond);
          expect(attentionPainter.color, AppVisualTokens.light.statusAttention);
          expect(warningPainter.shape, StatusDotShape.roundedSquare);
          // colorOverride keeps the tone-derived shape (ring for muted).
          expect(overridePainter.shape, StatusDotShape.ring);
          expect(overridePainter.color, Colors.amber);
          expect(
            overridePainter.border,
            const BorderSide(color: Colors.white, width: 1.5),
          );

          // Labeled StatusDot exposes its semanticLabel.
          final labeledSem = tester.getSemantics(
            find.byKey(const Key('dot.static')),
          );
          expect(labeledSem.label, '2 项待你决定');

          // Unlabeled StatusDot wraps its painted indicator in ExcludeSemantics.
          expect(
            find.ancestor(
              of: find.byKey(const Key('dot.override')),
              matching: find.byType(ExcludeSemantics),
            ),
            findsOneWidget,
          );
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'StatusBadge renders labels, optional StatusIcon, live ripple, and compact variant',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                StatusBadge(tone: StatusTone.live, label: '执行中', live: true),
                StatusBadge(
                  tone: StatusTone.warning,
                  label: '待重审',
                  showIcon: false,
                ),
                StatusBadge(
                  tone: StatusTone.live,
                  label: '执行中',
                  live: true,
                  compact: true,
                ),
                StatusBadge(
                  tone: StatusTone.attention,
                  label: '待介入',
                  live: true,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('执行中'), findsNWidgets(2));
        expect(find.text('待重审'), findsOneWidget);
        expect(find.text('待介入'), findsOneWidget);
        expect(find.byType(StatusIcon), findsNWidgets(3));
        expect(find.byIcon(LucideIcons.circleDot), findsNWidgets(2));
        expect(find.byIcon(LucideIcons.circleAlert), findsOneWidget);
        final attentionBadgeIcon = tester.widget<StatusIcon>(
          find.descendant(
            of: find.ancestor(
              of: find.text('待介入'),
              matching: find.byType(StatusBadge),
            ),
            matching: find.byType(StatusIcon),
          ),
        );
        expect(attentionBadgeIcon.animatesRipple, isFalse);
      },
    );

    testWidgets(
      'TicketStatusIcon delegates to StatusIcon and preserves key and slotSize',
      (tester) async {
        const workingTicket = TicketSummary(
          id: 'T-901',
          shortName: 't-901',
          title: 'Working Ticket',
          phase: TicketPhase.working,
        );

        const reviewTicket = TicketSummary(
          id: 'T-902',
          shortName: 't-902',
          title: 'Review Ticket',
          phase: TicketPhase.personReview,
        );

        await tester.pumpWidget(
          wrap(
            const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TicketStatusIcon(ticket: workingTicket, size: 13.5),
                TicketStatusIcon(ticket: reviewTicket, size: 13.5),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(StatusIcon), findsNWidgets(2));
        expect(
          find.byKey(const Key('shell.ticketTile.dot.working.T-901')),
          findsOneWidget,
        );
        final icon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('shell.ticketTile.dot.working.T-901')),
            matching: find.byType(Icon),
          ),
        );
        expect(icon.icon, LucideIcons.circleDot);
        expect(icon.size, 13.5);
        expect(
          tester.getSize(find.byType(TicketStatusIcon).first),
          const Size(13.5, 13.5),
        );

        final reviewIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('shell.ticketTile.dot.person.T-902')),
            matching: find.byType(Icon),
          ),
        );
        expect(reviewIcon.icon, LucideIcons.circleDashedCheck);
      },
    );

    test('system CJK typography configures even leading distribution', () {
      for (final fTheme in [
        systemCjkLightDesktopTheme,
        systemCjkDarkDesktopTheme,
      ]) {
        expect(
          fTheme.typography.body.sm.leadingDistribution,
          TextLeadingDistribution.even,
        );
        expect(
          fTheme.typography.body.xs.leadingDistribution,
          TextLeadingDistribution.even,
        );
        expect(
          fTheme.typography.display.sm.leadingDistribution,
          TextLeadingDistribution.even,
        );
      }
    });

    testWidgets(
      'StatusIcon centers vertically alongside single-line CJK plan row text',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            const Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                StatusIcon(
                  tone: StatusTone.warning,
                  size: 13.5,
                  slotSize: 16,
                  iconKey: Key('align.icon'),
                  iconOverride: LucideIcons.circleDashedCheck,
                ),
                SizedBox(width: 6),
                Text(
                  '控件库 oncall 能力接入',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.25,
                    leadingDistribution: TextLeadingDistribution.even,
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        final iconCenterY = tester
            .getCenter(
              find.descendant(
                of: find.byKey(const Key('align.icon')),
                matching: find.byType(Icon),
              ),
            )
            .dy;
        final textCenterY = tester.getCenter(find.text('控件库 oncall 能力接入')).dy;
        expect(iconCenterY, closeTo(textCenterY, 1.0));
      },
    );
  });
}
