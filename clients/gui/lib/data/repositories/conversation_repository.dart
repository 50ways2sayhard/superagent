import '../../core/models/hub_models.dart';
import '../../core/protocol/superagent_client.dart';

/// Narrow repository port for Main Session conversation stream, instruct,
/// control proposals, and structured user questions.
abstract interface class ConversationRepository {
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    int? limit,
    String? to,
    int waitMs = 0,
  });
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
  });
  Future<AskResult> createTaskFromIssue({
    required String text,
    required String requestId,
    required ExternalIssueRef externalIssue,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
  });
  Future<ControlProposalCardMeta> confirmProposal(String proposalId);
  Future<ControlProposalCardMeta> cancelProposal(String proposalId);
  Future<QuestionCardMeta> answerQuestion({
    required String questionId,
    required List<QuestionAnswerMeta> answers,
    QuestionRememberOption? remember,
  });
  Future<QuestionCardMeta> dismissQuestion(String questionId);
  Future<List<QuestionCardMeta>> questions({String status = 'pending'});
  Future<void> setSnooze({
    required String targetKind,
    required String targetId,
    int? snoozedUntil,
  });
  Future<TranscriptExportResult> exportConversation({
    String? to,
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  });
}

class TransportConversationRepository implements ConversationRepository {
  final SuperAgentTransport _transport;

  const TransportConversationRepository(this._transport);

  @override
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    int? limit,
    String? to,
    int waitMs = 0,
  }) => _transport.conversation(
    after: after,
    before: before,
    limit: limit,
    to: to,
    waitMs: waitMs,
  );

  @override
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
  }) => _transport.instruct(
    text: text,
    requestId: requestId,
    scope: scope,
    role: role,
    dependsOn: dependsOn,
    startMode: startMode,
    replyToId: replyToId,
    fork: fork,
    to: to,
    images: images,
    permissionMode: permissionMode,
    sandboxPolicy: sandboxPolicy,
    effort: effort,
  );

  @override
  Future<AskResult> createTaskFromIssue({
    required String text,
    required String requestId,
    required ExternalIssueRef externalIssue,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
  }) => _transport.createTaskFromIssue(
    text: text,
    requestId: requestId,
    externalIssue: externalIssue,
    scope: scope,
    role: role,
    dependsOn: dependsOn,
    startMode: startMode,
  );

  @override
  Future<ControlProposalCardMeta> confirmProposal(String proposalId) =>
      _transport.confirmProposal(proposalId);

  @override
  Future<ControlProposalCardMeta> cancelProposal(String proposalId) =>
      _transport.cancelProposal(proposalId);

  @override
  Future<QuestionCardMeta> answerQuestion({
    required String questionId,
    required List<QuestionAnswerMeta> answers,
    QuestionRememberOption? remember,
  }) => _transport.answerQuestion(
    questionId: questionId,
    answers: answers,
    remember: remember,
  );

  @override
  Future<QuestionCardMeta> dismissQuestion(String questionId) =>
      _transport.dismissQuestion(questionId);

  @override
  Future<List<QuestionCardMeta>> questions({String status = 'pending'}) =>
      _transport.questions(status: status);

  @override
  Future<void> setSnooze({
    required String targetKind,
    required String targetId,
    int? snoozedUntil,
  }) => _transport.setSnooze(
    targetKind: targetKind,
    targetId: targetId,
    snoozedUntil: snoozedUntil,
  );

  @override
  Future<TranscriptExportResult> exportConversation({
    String? to,
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  }) => _transport.exportConversation(
    to: to,
    includeTimestamps: includeTimestamps,
    includeToolSummaries: includeToolSummaries,
  );
}
