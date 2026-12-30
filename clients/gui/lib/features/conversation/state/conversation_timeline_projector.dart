import '../../../core/models/hub_models.dart';
import 'service_notice.dart';

final _dedupMarkdownPattern = RegExp(r'[#*_`>]');
final _dedupWhitespacePattern = RegExp(r'\s+');
final _dedupTrailingEllipsisPattern = RegExp(r'(?:\.{3}|…)+$');

const _minSubstringDedupLength = 24;
const _dedupChunkLength = 8;
const _dedupChunkStride = 16;

String _normalizeForDedup(String s) => s
    .replaceAll(_dedupMarkdownPattern, '')
    .replaceAll(_dedupWhitespacePattern, '')
    .replaceFirst(_dedupTrailingEllipsisPattern, '');

/// Exact + prefix + strided-chunk substring index over normalized message
/// bodies so `projectTaskDetailItems` preserves identical deduplication
/// semantics without an `O(R * M * L)` scan.
class _MessageBodyDedupIndex {
  final Set<String> _exactBodies;
  final List<String> _sortedBodies;
  final int _maxBodyLength;
  Map<String, List<int>>? _substringIndex;

  _MessageBodyDedupIndex._(
    this._exactBodies,
    this._sortedBodies,
    this._maxBodyLength,
  );

  factory _MessageBodyDedupIndex.fromMessages(List<TicketMessage> messages) {
    final exact = <String>{};
    var maxLen = 0;
    for (final m in messages) {
      final norm = _normalizeForDedup(m.body);
      if (norm.isEmpty) continue;
      if (exact.add(norm) && norm.length > maxLen) {
        maxLen = norm.length;
      }
    }
    final sorted = exact.toList()..sort();
    return _MessageBodyDedupIndex._(exact, sorted, maxLen);
  }

  bool matches(String norm) {
    if (_sortedBodies.isEmpty) return false;
    if (_exactBodies.contains(norm)) return true;
    if (_hasPrefixMatch(norm)) return true;
    if (norm.length < _minSubstringDedupLength ||
        norm.length > _maxBodyLength) {
      return false;
    }
    return _hasSubstringMatch(norm);
  }

  bool _hasPrefixMatch(String norm) {
    var lo = 0;
    var hi = _sortedBodies.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_sortedBodies[mid].compareTo(norm) < 0) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo < _sortedBodies.length && _sortedBodies[lo].startsWith(norm);
  }

  Map<String, List<int>> _ensureSubstringIndex() {
    final existing = _substringIndex;
    if (existing != null) return existing;
    final index = <String, List<int>>{};
    for (var i = 0; i < _sortedBodies.length; i++) {
      final body = _sortedBodies[i];
      if (body.length < _minSubstringDedupLength) continue;
      for (
        var offset = 0;
        offset + _dedupChunkLength <= body.length;
        offset += _dedupChunkStride
      ) {
        final chunk = body.substring(offset, offset + _dedupChunkLength);
        final bucket = index.putIfAbsent(chunk, () => <int>[]);
        if (bucket.isEmpty || bucket.last != i) {
          bucket.add(i);
        }
      }
    }
    _substringIndex = index;
    return index;
  }

  bool _hasSubstringMatch(String norm) {
    final index = _ensureSubstringIndex();
    Set<int>? checked;
    for (var delta = 0; delta < _dedupChunkStride; delta++) {
      final chunk = norm.substring(delta, delta + _dedupChunkLength);
      final candidates = index[chunk];
      if (candidates == null) continue;
      for (final bodyIdx in candidates) {
        if (checked != null && !checked.add(bodyIdx)) continue;
        final body = _sortedBodies[bodyIdx];
        if (body.length >= norm.length && body.contains(norm)) {
          return true;
        }
        checked ??= <int>{bodyIdx};
      }
    }
    return false;
  }
}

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
  _MessageBodyDedupIndex? dedupIndex;
  final roleNotes = <ConversationItemView>[];
  for (final c in conversationItems) {
    if (!c.isRole || c.ticketId != ticketId) continue;
    if (visibleMessages.isNotEmpty) {
      // Main-session TaskCards are inbox summaries of this ticket's own
      // report; once full ticket messages exist, never duplicate the card
      // (and its self-pointing "查看完整结果" button) inside the detail pane.
      if (c.taskCard != null || c.taskCards.isNotEmpty) {
        continue;
      }
      final norm = _normalizeForDedup(c.text);
      if (norm.isNotEmpty) {
        dedupIndex ??= _MessageBodyDedupIndex.fromMessages(visibleMessages);
        if (dedupIndex.matches(norm)) continue;
      }
    }
    roleNotes.add(c);
  }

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
