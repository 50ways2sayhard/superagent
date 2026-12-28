class ComposerReplyTarget {
  final int? conversationId;
  final String? ticketId;
  final int? planId;
  final String? planSlug;
  final String author;
  final String preview;
  final bool defaultFork;
  final bool isFork;
  final String? jumpTargetId;

  const ComposerReplyTarget({
    this.conversationId,
    this.ticketId,
    this.planId,
    this.planSlug,
    required this.author,
    required this.preview,
    required this.defaultFork,
    required this.isFork,
    this.jumpTargetId,
  });

  bool get isPlanTarget => planId != null && planId! > 0;

  ComposerReplyTarget copyWith({bool? isFork}) => ComposerReplyTarget(
    conversationId: conversationId,
    ticketId: ticketId,
    planId: planId,
    planSlug: planSlug,
    author: author,
    preview: preview,
    defaultFork: defaultFork,
    isFork: isFork ?? this.isFork,
    jumpTargetId: jumpTargetId,
  );

  @override
  bool operator ==(Object other) =>
      other is ComposerReplyTarget &&
      other.conversationId == conversationId &&
      other.ticketId == ticketId &&
      other.planId == planId &&
      other.planSlug == planSlug &&
      other.author == author &&
      other.preview == preview &&
      other.defaultFork == defaultFork &&
      other.isFork == isFork &&
      other.jumpTargetId == jumpTargetId;

  @override
  int get hashCode => Object.hash(
    conversationId,
    ticketId,
    planId,
    planSlug,
    author,
    preview,
    defaultFork,
    isFork,
    jumpTargetId,
  );
}
