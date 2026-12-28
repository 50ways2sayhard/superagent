import 'package:equatable/equatable.dart';

import '../../../core/models/hub_models.dart';
import '../../plans/state/plan_search_query.dart';
import '../../tickets/state/artifact_search_query.dart';
import '../../tickets/state/ticket_search_query.dart';

enum QuickSearchResultKind { ticket, plan, deliverable, applyToWork }

class QuickSearchItem extends Equatable {
  final QuickSearchResultKind kind;
  final String id;
  final String title;
  final String? subtitle;
  final String? badge;
  final TicketSummary? ticket;
  final PlanSummary? plan;
  final DeliverableView? deliverable;

  const QuickSearchItem({
    required this.kind,
    required this.id,
    required this.title,
    this.subtitle,
    this.badge,
    this.ticket,
    this.plan,
    this.deliverable,
  });

  @override
  List<Object?> get props => [
    kind,
    id,
    title,
    subtitle,
    badge,
    ticket,
    plan,
    deliverable,
  ];
}

/// Aggregates and filters tickets, plans, and non-handoff deliverables for the
/// shell-level quick-search overlay, appending a quick action to apply the
/// query to the active Work view search bar.
List<QuickSearchItem> buildQuickSearchItems({
  required String query,
  required List<TicketSummary> tickets,
  required List<PlanSummary> plans,
  required List<DeliverableView> deliverables,
  String activeWorkTargetLabel = '工作',
  int maxPerGroup = 8,
  int emptyLimitPerGroup = 5,
  int? nowMs,
}) {
  final trimmed = query.trim();
  final effectiveNowMs = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final limit = trimmed.isEmpty ? emptyLimitPerGroup : maxPerGroup;

  final ticketProjectById = buildTicketProjectMap(tickets);

  String? resolveProject(DeliverableView d) =>
      resolveDeliverableProject(d, ticketProjectById: ticketProjectById);

  final items = <QuickSearchItem>[];

  // 1. Tickets
  final parsedTicket = parseTicketSearchQuery(trimmed);
  final matchedTickets = tickets.where((t) {
    if (trimmed.isEmpty) return true;
    return matchesTicketSearchQuery(parsedTicket, t, nowMs: effectiveNowMs);
  }).toList();
  for (final t in matchedTickets.take(limit)) {
    final subtitleParts = <String>[
      t.id,
      if ((t.project?.trim() ?? '').isNotEmpty) t.project!.trim(),
      if ((t.role?.trim() ?? '').isNotEmpty) t.role!.trim(),
    ];
    items.add(
      QuickSearchItem(
        kind: QuickSearchResultKind.ticket,
        id: 'ticket:${t.id}',
        title: t.title.trim().isNotEmpty ? t.title.trim() : t.id,
        subtitle: subtitleParts.join(' · '),
        badge: t.phase.label,
        ticket: t,
      ),
    );
  }

  // 2. Plans
  final parsedPlan = parsePlanSearchQuery(trimmed);
  final matchedPlans = plans.where((p) {
    if (trimmed.isEmpty) return true;
    return matchesPlanSearchQuery(
      parsedPlan,
      p,
      legacyStatusFilter: 'all',
      nowMs: effectiveNowMs,
    );
  }).toList();
  for (final p in matchedPlans.take(limit)) {
    final subtitleParts = <String>[
      '#${p.id}',
      if (p.slug.trim().isNotEmpty) p.slug.trim(),
      if ((p.project?.trim() ?? '').isNotEmpty) p.project!.trim(),
    ];
    items.add(
      QuickSearchItem(
        kind: QuickSearchResultKind.plan,
        id: 'plan:${p.id}',
        title: p.title.trim().isNotEmpty ? p.title.trim() : 'Plan #${p.id}',
        subtitle: subtitleParts.join(' · '),
        badge: p.status.label,
        plan: p,
      ),
    );
  }

  // 3. Deliverables (excluding internal handoffs)
  final parsedArtifact = parseArtifactSearchQuery(trimmed);
  final matchedDeliverables = deliverables.where((d) {
    if (d.kind == 'handoff') return false;
    if (trimmed.isEmpty) return true;
    return matchesArtifactSearchQuery(
      parsedArtifact,
      d,
      resolvedProject: resolveProject(d),
    );
  }).toList();
  for (final d in matchedDeliverables.take(limit)) {
    final resolvedProject = resolveProject(d);
    final subtitleParts = <String>[
      if (d.ticketId.trim().isNotEmpty) d.ticketId.trim(),
      if (resolvedProject != null && resolvedProject.isNotEmpty)
        resolvedProject,
      if ((d.role?.trim() ?? '').isNotEmpty) d.role!.trim(),
      if ((d.filePath?.trim() ?? '').isNotEmpty) d.filePath!.trim(),
    ];
    final title = (d.title?.trim().isNotEmpty ?? false)
        ? d.title!.trim()
        : (d.filePath?.trim().isNotEmpty ?? false)
        ? d.filePath!.trim()
        : '产物 #${d.reportId}';
    items.add(
      QuickSearchItem(
        kind: QuickSearchResultKind.deliverable,
        id: 'deliverable:${d.reportId}',
        title: title,
        subtitle: subtitleParts.isEmpty ? null : subtitleParts.join(' · '),
        badge: artifactKindDisplayLabel(artifactPrimaryKindOf(d)),
        deliverable: d,
      ),
    );
  }

  // 4. Quick action: apply query to active Work view search bar
  final actionTitle = trimmed.isEmpty
      ? '在「$activeWorkTargetLabel」搜索栏中筛选'
      : '在「$activeWorkTargetLabel」中筛选「$trimmed」';
  items.add(
    QuickSearchItem(
      kind: QuickSearchResultKind.applyToWork,
      id: 'action:applyToWork',
      title: actionTitle,
      subtitle: '跳转到工作视图并聚焦本地搜索栏',
    ),
  );

  return items;
}
