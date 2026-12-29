import '../../../core/models/hub_models.dart';
import '../../../core/ui_labels.dart';
export '../../conversation/state/service_notice.dart'
    show isAckOrServiceNotice, isHubServiceNotice;

/// Formats a non-accepted routing outcome (`eval_failed`, `not_admitted`, etc.)
/// into a human-readable Chinese error message, or returns null while still
/// queued or once a ticket exists.
String? formatOutcomeError(TicketUpdatesSnapshot snap, {String? ticketId}) {
  if (ticketId != null ||
      snap.outcome == null ||
      snap.outcome == 'queued' ||
      snap.outcome == 'accepted' ||
      snap.outcome == 'unknown' ||
      snap.outcome == 'handled_direct') {
    return null;
  }
  final rawReason = snap.reason?.trim();
  final reason = rawReason != null && rawReason.isNotEmpty
      ? '（${routingReasonLabel(rawReason)}）'
      : '';
  final detailText = snap.detail?.trim();
  final detail = detailText != null && detailText.isNotEmpty
      ? '：$detailText'
      : '';
  return switch (snap.outcome) {
    'eval_failed' => '主会话分单失败$reason$detail',
    'not_admitted' => '请求未被接纳$reason$detail',
    'filtered' => '请求已被过滤$reason$detail',
    'ignored' || 'dropped' => '请求已忽略$reason$detail',
    'stopped' => '请求已停止$reason$detail',
    _ => '请求未被接纳：${whyOutcomeLabel(snap.outcome!)}$reason$detail',
  };
}
