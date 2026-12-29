// Shared Chinese user-facing Hub system copy helpers for engine notices.
// Maps internal placement, intake, and routing reject codes to plain Chinese
// without leaking raw enum tokens (`provider_not_allowed`, `allowlist`, etc.).

export function formatRejectReason(reason: string): string {
  switch (reason.trim()) {
    case 'provider_not_allowed':
      return '模型服务商不符合当前数据安全级别要求'
    case 'reviewer_model_provider_not_allowed':
      return '审核角色所用模型服务商不符合当前数据安全级别要求'
    case 'class_not_satisfied':
      return '本机执行器不满足所需能力级别'
    case 'pinned_elsewhere':
      return '会话已绑定到其他执行器'
    case 'not_allowlisted':
      return '当前账号暂无执行任务权限'
    default:
      return reason
  }
}

export function formatEvalFailureReason(reason: string): string {
  switch (reason.trim()) {
    case 'model_error':
      return '模型服务异常'
    case 'eval_failed':
      return '意图评估失败'
    case 'timeout':
      return '响应超时'
    case 'rate_limited':
      return '请求过于频繁'
    case 'aborted':
      return '已中断'
    default:
      return reason
  }
}

export function formatEvalFailureNotice(reason: string, error?: string): string {
  const label = formatEvalFailureReason(reason)
  const detail = error?.trim() || '请稍后重试。'
  return `未能完成任务分派（${label}）：${detail}`
}

export function formatNotAllowlistedNotice(login: string): string {
  return `账号 ${login} 当前不在允许执行任务的名单中，请联系管理员开通使用权限。`
}

export function formatRoleUnplacedNotice(
  roleName: string,
  ticketId: string,
  reason: string,
): string {
  return `角色 ${roleName} 暂时无法承接工单 ${ticketId}（${formatRejectReason(reason)}）。请调整角色配置后回复重试。`
}

export function formatDeferredTrackingNotice(ticketId: string, kind: 'backlog' | 'deps'): string {
  const status = kind === 'backlog' ? '已加入待办队列' : '正在等待前置依赖完成'
  return `已记录工单 ${ticketId}（${status}）。`
}

function formatRejectReasonsSuffix(reasons: string[]): string {
  const labels = [...new Set(reasons.map((r) => formatRejectReason(r)).filter(Boolean))]
  return labels.length > 0 ? `（${labels.join('；')}）` : ''
}

export function formatReviewUnplacedNotice(ticketId: string, reasons: string[]): string {
  const why = formatRejectReasonsSuffix(reasons)
  return `暂时没有可用的审核执行器承接工单 ${ticketId} 的审核${why}。当前工作已完成但尚未审核，请调整审核执行器配置后回复重试，或直接关闭工单。`
}

export function formatWorkerUnplacedNotice(ticketId: string, reasons: string[]): string {
  const why = formatRejectReasonsSuffix(reasons)
  return `本机暂无可用的执行器承接工单 ${ticketId}${why}。请调整本机执行器配置后回复重试。`
}
