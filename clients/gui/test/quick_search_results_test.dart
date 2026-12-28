import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/shell/state/quick_search_results.dart';

void main() {
  group('buildQuickSearchItems', () {
    const tickets = [
      TicketSummary(
        id: 'T-app-1',
        shortName: 'oauth-login',
        title: 'Implement OAuth login',
        project: 'app',
        role: 'coder',
        phase: TicketPhase.working,
      ),
      TicketSummary(
        id: 'T-web-2',
        shortName: 'dark-theme',
        title: 'Polish dark theme',
        project: 'web',
        role: 'designer',
        phase: TicketPhase.idle,
      ),
    ];

    const plans = [
      PlanSummary(
        id: 10,
        slug: 'oauth-rollout',
        title: 'OAuth Rollout Plan',
        status: PlanStatus.executing,
        project: 'app',
      ),
      PlanSummary(
        id: 11,
        slug: 'perf-sprint',
        title: 'Performance Sprint',
        status: PlanStatus.drafting,
        project: 'web',
      ),
    ];

    const deliverables = [
      DeliverableView(
        reportId: 101,
        ticketId: 'T-app-1',
        assignmentId: 'A-1',
        role: 'coder',
        status: 'ready',
        kind: 'document',
        title: 'OAuth Architecture Spec',
        filePath: 'docs/oauth.md',
        at: 1700000001000,
      ),
      DeliverableView(
        reportId: 102,
        ticketId: 'T-app-1',
        assignmentId: 'A-1',
        role: 'coder',
        status: 'ready',
        kind: 'handoff',
        title: 'OAuth Internal Handoff',
        at: 1700000002000,
      ),
    ];

    test('filters across tickets, plans, and non-handoff deliverables', () {
      final items = buildQuickSearchItems(
        query: 'oauth',
        tickets: tickets,
        plans: plans,
        deliverables: deliverables,
        activeWorkTargetLabel: '产物库',
      );

      expect(items.map((e) => e.id).toList(), [
        'ticket:T-app-1',
        'plan:10',
        'deliverable:101',
        'action:applyToWork',
      ]);
      expect(items.last.title, '在「产物库」中筛选「oauth」');
    });

    test('resolves deliverable project from originating ticket', () {
      final items = buildQuickSearchItems(
        query: 'project:app',
        tickets: tickets,
        plans: plans,
        deliverables: deliverables,
      );

      expect(
        items.any((e) => e.id == 'deliverable:101'),
        isTrue,
        reason: 'Deliverable without direct project inherits ticket project',
      );
      expect(items.any((e) => e.id == 'deliverable:102'), isFalse);
    });

    test('returns applyToWork action even when no entities match', () {
      final items = buildQuickSearchItems(
        query: 'nonexistent-xyz',
        tickets: tickets,
        plans: plans,
        deliverables: deliverables,
      );

      expect(items.length, 1);
      expect(items.single.kind, QuickSearchResultKind.applyToWork);
    });
  });
}
