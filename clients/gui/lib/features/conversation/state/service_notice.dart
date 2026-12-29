final _closedNoticePattern = RegExp(r'^T-[A-Za-z0-9_-]+ was closed by ');

/// Returns true for mechanical Hub service notices (`On it — tracking as ...`,
/// `Carrying that on as part of ...`, `T-x was closed by ...`) mirroring
/// `src/hub/engine/effects.ts`.
bool isHubServiceNotice(String text, [String? ticketId]) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return false;
  if (trimmed.startsWith('On it — tracking as ') ||
      trimmed.startsWith('已接单，工单号 ') ||
      trimmed.startsWith('Carrying that on as part of ')) {
    return true;
  }
  if (ticketId != null && trimmed.startsWith('$ticketId was closed by')) {
    return true;
  }
  return _closedNoticePattern.hasMatch(trimmed);
}

/// Returns true for mechanical Hub service notices plus short Router ack
/// prefixes (`On it:`, `On it (`) suppressed from duplicate conversational
/// bubbles and reply previews in the main session stream.
bool isAckOrServiceNotice(String text, [String? ticketId]) {
  if (isHubServiceNotice(text, ticketId)) return true;
  final trimmed = text.trim();
  return trimmed.startsWith('On it:') || trimmed.startsWith('On it (');
}
