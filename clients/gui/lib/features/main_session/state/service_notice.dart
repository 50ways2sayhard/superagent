import '../../../core/models/hub_models.dart';
export '../../conversation/state/service_notice.dart'
    show isAckOrServiceNotice, isHubServiceNotice;

/// Formats a non-accepted routing outcome (`eval_failed`, `not_admitted`, etc.)
/// into a human-readable error message, or returns null while still queued or
/// once a ticket exists.
String? formatOutcomeError(TicketUpdatesSnapshot snap, {String? ticketId}) {
  if (ticketId != null ||
      snap.outcome == null ||
      snap.outcome == 'queued' ||
      snap.outcome == 'accepted' ||
      snap.outcome == 'unknown' ||
      snap.outcome == 'handled_direct') {
    return null;
  }
  final reason = snap.reason != null ? ' (${snap.reason})' : '';
  final detailText = snap.detail?.trim();
  final detail = detailText != null && detailText.isNotEmpty
      ? ': $detailText'
      : '';
  if (snap.outcome == 'eval_failed') {
    return '主会话分单失败$reason$detail';
  }
  return '请求未被接纳: ${snap.outcome}$reason$detail';
}
