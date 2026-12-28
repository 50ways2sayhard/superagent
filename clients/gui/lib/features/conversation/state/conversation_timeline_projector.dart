import '../../../core/models/hub_models.dart';
import 'service_notice.dart';

String _normalizeForDedup(String s) => s
    .replaceAll(RegExp(r'[#*_`>]'), '')
    .replaceAll(RegExp(r'\s+'), '')
    .replaceFirst(RegExp(r'(?:\.{3}|…)+$'), '');

bool _hasVisualContent(ConversationItemView r) =>
    r.text.trim().isNotEmpty ||
    r.images.isNotEmpty ||
    r.questionCard != null ||
    r.allProposalCards.isNotEmpty ||
    r.actionReceipts.isNotEmpty ||
    r.planCard != null ||
    r.planNotice != null;

/// Projects conclusive chat items for the compact Right Panel Task Detail pane
/// (inputs + role notes + non-ack ticket messages) using [ConversationItemView.copyWith]
/// so card/attachment fields are never dropped when normalizing self-cards.
List<ConversationItemView> projectTaskDetailItems({
  required TicketSummary ticket,
  required List<TicketInput> inputs,
  required List<TicketMessage> messages,
  required List<ConversationItemView> conversationItems,
}) {
  final ticketId = ticket.id;
  final visibleMessages = [
    for (final m in messages)
      if (!isHubServiceNotice(m.body, ticketId)) m,
  ];
  final messageBodies = [
    for (final m in visibleMessages) _normalizeForDedup(m.body),
  ];
  final roleNotes = conversationItems.where((c) {
    if (!c.isRole || c.ticketId != ticketId) return false;
    // Main-session TaskCards are inbox summaries of this ticket's own
    // report; once full ticket messages exist, never duplicate the card
    // (and its self-pointing "查看完整结果" button) inside the detail pane.
    if (visibleMessages.isNotEmpty &&
        (c.taskCard != null || c.taskCards.isNotEmpty)) {
      return false;
    }
    final norm = _normalizeForDedup(c.text);
    if (norm.isNotEmpty &&
        messageBodies.any(
          (b) => b.startsWith(norm) || (norm.length >= 24 && b.contains(norm)),
        )) {
      return false;
    }
    return true;
  }).toList();

  final seenIds = <int>{};
  int nextSyntheticId(int preferred) {
    var candidate = preferred;
    while (!seenIds.add(candidate)) {
      candidate--;
    }
    return candidate;
  }

  final out = <ConversationItemView>[];
  for (var idx = 0; idx < inputs.length; idx++) {
    final i = inputs[idx];
    // Image-only asks still describe work the ticket was given: keep them.
    if (i.text.trim().isEmpty && i.images.isEmpty) continue;
    out.add(
      ConversationItemView(
        id: nextSyntheticId(-1000000 - idx),
        speaker: 'person',
        author: i.author,
        ticketId: ticketId,
        text: i.text.trim(),
        at: i.at,
        images: i.images,
      ),
    );
  }
  for (final r in roleNotes) {
    if (!_hasVisualContent(r)) continue;
    if (!seenIds.add(r.id)) continue;
    final stripSelfCardOrForwarded =
        r.taskCard != null ||
        r.taskCards.isNotEmpty ||
        (r.effectiveOrigin == ConversationOrigin.forwarded &&
            r.planCard == null &&
            r.planNotice == null);
    out.add(
      stripSelfCardOrForwarded
          ? r.copyWith(origin: ConversationOrigin.direct, clearTaskCards: true)
          : r,
    );
  }
  for (var idx = 0; idx < visibleMessages.length; idx++) {
    final m = visibleMessages[idx];
    if (m.body.trim().isEmpty) continue;
    out.add(
      ConversationItemView(
        id: nextSyntheticId(-2000000 - (m.id > 0 ? m.id : idx)),
        speaker: 'role',
        author: ticket.role ?? '助手',
        role: ticket.role,
        ticketId: ticketId,
        text: m.body.trim(),
        at: m.at,
      ),
    );
  }
  out.sort((a, b) {
    if (a.at != b.at) return a.at.compareTo(b.at);
    if (a.isPerson != b.isPerson) return a.isPerson ? -1 : 1;
    return a.id.compareTo(b.id);
  });
  return out;
}
