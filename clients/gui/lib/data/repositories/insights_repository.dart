import '../../core/models/hub_models.dart';
import '../../core/protocol/superagent_client.dart';

/// Narrow repository port for Decision Log, Layered Memory, Token/Cost Usage,
/// and Health Board recovery actions.
abstract interface class InsightsRepository {
  Future<List<DecisionLogEntryView>> decisionLog({
    String? scope,
    String? topic,
  });
  Future<DecisionLogEntryView> addDecisionLog({
    required String kind,
    required String topic,
    required String quote,
    String? scope,
    String? ticketId,
  });
  Future<DecisionLogEntryView> updateDecisionLog({
    required int id,
    String? kind,
    String? topic,
    String? quote,
    String? scope,
  });
  Future<void> deleteDecisionLog(int id);
  Future<MemoriesResponse> memories({
    String? scopeKind,
    String? scopeId,
    String? horizon,
    String? trust,
    String? status,
    String? keyPrefix,
    String? query,
    bool pendingPromotionOnly = false,
    bool includeArchived = false,
    bool includeContent = true,
    int? limit,
  });
  Future<MemoryEntryView> memoryDetail(int id);
  Future<MemoryEntryView> saveMemory({
    int? id,
    String? horizon,
    required String scopeKind,
    String? scopeId,
    String? trust,
    required String key,
    required String abstractText,
    String? content,
  });
  Future<void> deleteMemory(int id);
  Future<({MemoryEntryView source, MemoryEntryView promoted})> promoteMemory({
    required int id,
    String? scopeKind,
    String? scopeId,
    String? key,
    String? abstractText,
    String? content,
  });
  Future<MemoryEntryView> dismissMemoryPromotion(int id);
  Future<UsageSummaryView> usage({String? ticketId});
  Future<void> retryHealthItem({required String kind, required int id});
  Future<void> dismissHealthItem({required String kind, required int id});
  Future<HubStatus> status();
  Future<DebugDoctorView> debugDoctor();
  Future<DebugQueuesView> debugQueues({
    String queue = 'all',
    String state = 'all',
    int limit = 30,
  });
  Future<DebugJournalView> debugJournal({
    String? kindPrefix,
    String? ticketId,
    int limit = 40,
  });
  Future<DebugBundleView> debugBundle({
    String scope = 'hub',
    String? ref,
    String format = 'markdown',
  });
}

class TransportInsightsRepository implements InsightsRepository {
  final SuperAgentTransport _transport;

  const TransportInsightsRepository(this._transport);

  @override
  Future<List<DecisionLogEntryView>> decisionLog({
    String? scope,
    String? topic,
  }) => _transport.decisionLog(scope: scope, topic: topic);

  @override
  Future<DecisionLogEntryView> addDecisionLog({
    required String kind,
    required String topic,
    required String quote,
    String? scope,
    String? ticketId,
  }) => _transport.addDecisionLog(
    kind: kind,
    topic: topic,
    quote: quote,
    scope: scope,
    ticketId: ticketId,
  );

  @override
  Future<DecisionLogEntryView> updateDecisionLog({
    required int id,
    String? kind,
    String? topic,
    String? quote,
    String? scope,
  }) => _transport.updateDecisionLog(
    id: id,
    kind: kind,
    topic: topic,
    quote: quote,
    scope: scope,
  );

  @override
  Future<void> deleteDecisionLog(int id) => _transport.deleteDecisionLog(id);

  @override
  Future<MemoriesResponse> memories({
    String? scopeKind,
    String? scopeId,
    String? horizon,
    String? trust,
    String? status,
    String? keyPrefix,
    String? query,
    bool pendingPromotionOnly = false,
    bool includeArchived = false,
    bool includeContent = true,
    int? limit,
  }) => _transport.memories(
    scopeKind: scopeKind,
    scopeId: scopeId,
    horizon: horizon,
    trust: trust,
    status: status,
    keyPrefix: keyPrefix,
    query: query,
    pendingPromotionOnly: pendingPromotionOnly,
    includeArchived: includeArchived,
    includeContent: includeContent,
    limit: limit,
  );

  @override
  Future<MemoryEntryView> memoryDetail(int id) => _transport.memoryDetail(id);

  @override
  Future<MemoryEntryView> saveMemory({
    int? id,
    String? horizon,
    required String scopeKind,
    String? scopeId,
    String? trust,
    required String key,
    required String abstractText,
    String? content,
  }) => _transport.saveMemory(
    id: id,
    horizon: horizon,
    scopeKind: scopeKind,
    scopeId: scopeId,
    trust: trust,
    key: key,
    abstractText: abstractText,
    content: content,
  );

  @override
  Future<void> deleteMemory(int id) => _transport.deleteMemory(id);

  @override
  Future<({MemoryEntryView source, MemoryEntryView promoted})> promoteMemory({
    required int id,
    String? scopeKind,
    String? scopeId,
    String? key,
    String? abstractText,
    String? content,
  }) => _transport.promoteMemory(
    id: id,
    scopeKind: scopeKind,
    scopeId: scopeId,
    key: key,
    abstractText: abstractText,
    content: content,
  );

  @override
  Future<MemoryEntryView> dismissMemoryPromotion(int id) =>
      _transport.dismissMemoryPromotion(id);

  @override
  Future<UsageSummaryView> usage({String? ticketId}) =>
      _transport.usage(ticketId: ticketId);

  @override
  Future<void> retryHealthItem({required String kind, required int id}) =>
      _transport.retryHealthItem(kind: kind, id: id);

  @override
  Future<void> dismissHealthItem({required String kind, required int id}) =>
      _transport.dismissHealthItem(kind: kind, id: id);

  @override
  Future<HubStatus> status() => _transport.status();

  @override
  Future<DebugDoctorView> debugDoctor() => _transport.debugDoctor();

  @override
  Future<DebugQueuesView> debugQueues({
    String queue = 'all',
    String state = 'all',
    int limit = 30,
  }) => _transport.debugQueues(queue: queue, state: state, limit: limit);

  @override
  Future<DebugJournalView> debugJournal({
    String? kindPrefix,
    String? ticketId,
    int limit = 40,
  }) => _transport.debugJournal(
    kindPrefix: kindPrefix,
    ticketId: ticketId,
    limit: limit,
  );

  @override
  Future<DebugBundleView> debugBundle({
    String scope = 'hub',
    String? ref,
    String format = 'markdown',
  }) => _transport.debugBundle(scope: scope, ref: ref, format: format);
}
