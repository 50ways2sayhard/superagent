import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/main_session/ui/router_timeline_builder.dart';

/// Synthetic benchmark fixture matching the performance target:
/// N = 500 conversation items, H = 100 history entries, T = 50 tickets.
({
  List<TicketSummary> tickets,
  List<RouterChatEntry> routerHistory,
  List<ConversationItemView> conversationItems,
  Map<String, List<TicketActivity>> activitiesByTicket,
})
buildLargeTimelineFixture({
  int conversationCount = 500,
  int historyCount = 100,
  int ticketCount = 50,
  int activitiesPerTicket = 20,
}) {
  final tickets = <TicketSummary>[
    for (var t = 0; t < ticketCount; t++)
      TicketSummary(
        id: 'T-$t',
        shortName: 't-$t',
        title: 'Ticket $t',
        role: t.isEven ? 'coder' : 'reviewer',
        phase: switch (t % 5) {
          0 => TicketPhase.working,
          1 => TicketPhase.personReview,
          2 => TicketPhase.idle,
          3 => TicketPhase.ended,
          _ => TicketPhase.archived,
        },
      ),
  ];

  final conversationItems = <ConversationItemView>[];
  final routerHistory = <RouterChatEntry>[];
  var nextId = 1;
  var nextAt = 100000;

  // Interleave person, role, and occasional router echo messages across tickets.
  for (var i = 0; i < conversationCount; i++) {
    final ticketIdx = (i ~/ 2) % ticketCount;
    final ticketId = 'T-$ticketIdx';
    final at = nextAt;
    nextAt += 1000;

    if (i % 10 == 9) {
      // Router echo item (tests router deduplication).
      conversationItems.add(
        ConversationItemView(
          id: nextId++,
          speaker: 'router',
          author: 'router',
          ticketId: ticketId,
          text: 'Router echo for $ticketId #$i',
          at: at,
        ),
      );
    } else if (i.isEven) {
      // Person ask (every 4th person ask is untagged to exercise origin & adoption).
      final untagged = (i % 8 == 0);
      final triggerId = 'gui:instruct:req-$i';
      conversationItems.add(
        ConversationItemView(
          id: nextId++,
          speaker: 'person',
          author: 'alice',
          triggerId: triggerId,
          ticketId: untagged ? null : ticketId,
          text: 'Ask turn $i on $ticketId',
          at: at,
          replyToId: i > 2 ? nextId - 2 : null,
        ),
      );
      if (routerHistory.length < historyCount - 10) {
        routerHistory.add(
          RouterChatEntry(
            requestId: 'req-$i',
            triggerId: routerHistory.length.isEven ? triggerId : null,
            text: 'Ask turn $i on $ticketId',
            disposition: 'accepted',
            ticketId: ticketId,
            at: at,
          ),
        );
      }
    } else {
      // Role reply.
      conversationItems.add(
        ConversationItemView(
          id: nextId++,
          speaker: 'role',
          author: ticketIdx.isEven ? 'coder' : 'reviewer',
          role: ticketIdx.isEven ? 'coder' : 'reviewer',
          ticketId: ticketId,
          status: 'ready',
          text: 'Reply turn $i on $ticketId',
          at: at,
        ),
      );
    }
  }

  // Add remaining unmatched history entries spanning before, mid-window, and after.
  var unmatchedIdx = 0;
  while (routerHistory.length < historyCount) {
    final at = switch (unmatchedIdx % 3) {
      0 => 50000 + unmatchedIdx,
      1 => 100000 + (unmatchedIdx * 5000) % (nextAt - 100000),
      _ => nextAt + 1000 + unmatchedIdx,
    };
    routerHistory.add(
      RouterChatEntry(
        requestId: 'req-unmatched-$unmatchedIdx',
        text: 'Unmatched prompt $unmatchedIdx',
        disposition: 'queued',
        ticketId: unmatchedIdx.isEven
            ? 'T-${unmatchedIdx % ticketCount}'
            : null,
        at: at,
      ),
    );
    unmatchedIdx++;
  }

  final activitiesByTicket = <String, List<TicketActivity>>{
    for (var t = 0; t < ticketCount; t++)
      'T-$t': [
        for (var a = 0; a < activitiesPerTicket; a++)
          TicketActivity(
            id: t * 1000 + a + 1,
            assignmentId: 'A-$t',
            kind: a.isEven ? 'tool' : 'text',
            text: 'Step $a on T-$t',
            at: 100000 + a * ((nextAt - 100000) ~/ activitiesPerTicket),
          ),
      ],
  };

  return (
    tickets: tickets,
    routerHistory: routerHistory,
    conversationItems: conversationItems,
    activitiesByTicket: activitiesByTicket,
  );
}

void main() {
  test('benchmarks buildRouterTimelinePlan on N=500, H=100, T=50', () {
    final fixture = buildLargeTimelineFixture();

    // Warm up JIT.
    for (var i = 0; i < 3; i++) {
      buildRouterTimelinePlan(
        tickets: fixture.tickets,
        routerHistory: fixture.routerHistory,
        conversationItems: fixture.conversationItems,
        activitiesByTicket: fixture.activitiesByTicket,
      );
    }

    const runs = 15;
    final samplesUs = <int>[];
    var entryCount = 0;
    for (var i = 0; i < runs; i++) {
      final sw = Stopwatch()..start();
      final plan = buildRouterTimelinePlan(
        tickets: fixture.tickets,
        routerHistory: fixture.routerHistory,
        conversationItems: fixture.conversationItems,
        activitiesByTicket: fixture.activitiesByTicket,
      );
      sw.stop();
      entryCount = plan.entries.length;
      samplesUs.add(sw.elapsedMicroseconds);
    }

    samplesUs.sort();
    final medianMs = samplesUs[samplesUs.length ~/ 2] / 1000.0;
    final p95Ms = samplesUs[(samplesUs.length * 95) ~/ 100] / 1000.0;
    final minMs = samplesUs.first / 1000.0;
    final meanMs =
        samplesUs.reduce((a, b) => a + b) / samplesUs.length / 1000.0;

    stdout.writeln(
      'buildRouterTimelinePlan (N=${fixture.conversationItems.length}, '
      'H=${fixture.routerHistory.length}, T=${fixture.tickets.length}, '
      'entries=$entryCount): '
      'min=${minMs.toStringAsFixed(3)} ms, '
      'median=${medianMs.toStringAsFixed(3)} ms, '
      'mean=${meanMs.toStringAsFixed(3)} ms, '
      'p95=${p95Ms.toStringAsFixed(3)} ms',
    );
    expect(medianMs, lessThan(16.0));
  });
}
