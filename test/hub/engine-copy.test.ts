import test from 'node:test'
import assert from 'node:assert/strict'
import {
  formatDeferredTrackingNotice,
  formatEvalFailureNotice,
  formatEvalFailureReason,
  formatNotAllowlistedNotice,
  formatRejectReason,
  formatReviewUnplacedNotice,
  formatRoleUnplacedNotice,
  formatWorkerUnplacedNotice,
} from '../../src/hub/engine/copy.ts'
import { ticketRoutes } from '../../src/api/routes/tickets.ts'
import type { ClientApiDeps } from '../../src/api/routes/types.ts'

test('hub engine copy helpers translate internal reject and eval codes to plain Chinese', () => {
  assert.equal(formatRejectReason('provider_not_allowed'), '模型服务商不符合当前数据安全级别要求')
  assert.equal(
    formatRejectReason('reviewer_model_provider_not_allowed'),
    '审核角色所用模型服务商不符合当前数据安全级别要求',
  )
  assert.equal(formatRejectReason('class_not_satisfied'), '本机执行器不满足所需能力级别')
  assert.equal(formatRejectReason('pinned_elsewhere'), '会话已绑定到其他执行器')
  assert.equal(formatRejectReason('not_allowlisted'), '当前账号暂无执行任务权限')
  assert.equal(formatRejectReason('future_unknown_code'), 'future_unknown_code')

  assert.equal(formatEvalFailureReason('model_error'), '模型服务异常')
  assert.equal(formatEvalFailureReason('eval_failed'), '意图评估失败')
  assert.equal(formatEvalFailureReason('timeout'), '响应超时')
  assert.equal(formatEvalFailureReason('custom_reason'), 'custom_reason')

  const evalNotice = formatEvalFailureNotice('model_error', '429 quota exceeded')
  assert.match(evalNotice, /^未能完成任务分派（模型服务异常）：429 quota exceeded$/)
  assert.doesNotMatch(evalNotice, /model_error/)

  const allowlistNotice = formatNotAllowlistedNotice('bob')
  assert.match(allowlistNotice, /账号 bob 当前不在允许执行任务的名单中/)
  assert.doesNotMatch(allowlistNotice, /allowlist/i)

  const roleNotice = formatRoleUnplacedNotice('DevRole', 'T-12345678', 'provider_not_allowed')
  assert.match(roleNotice, /角色 DevRole 暂时无法承接工单 T-12345678/)
  assert.match(roleNotice, /模型服务商不符合当前数据安全级别要求/)
  assert.doesNotMatch(roleNotice, /provider_not_allowed/)

  assert.equal(formatDeferredTrackingNotice('T-1', 'backlog'), '已记录工单 T-1（已加入待办队列）。')
  assert.equal(
    formatDeferredTrackingNotice('T-2', 'deps'),
    '已记录工单 T-2（正在等待前置依赖完成）。',
  )

  const reviewNotice = formatReviewUnplacedNotice('T-4', [
    'provider_not_allowed',
    'reviewer_model_provider_not_allowed',
  ])
  assert.match(reviewNotice, /暂时没有可用的审核执行器承接工单 T-4 的审核/)
  assert.match(reviewNotice, /模型服务商不符合当前数据安全级别要求/)
  assert.match(reviewNotice, /审核角色所用模型服务商不符合当前数据安全级别要求/)
  assert.doesNotMatch(reviewNotice, /provider_not_allowed|reviewer_model_provider_not_allowed/)

  const workerNotice = formatWorkerUnplacedNotice('T-5', [
    'pinned_elsewhere',
    'class_not_satisfied',
  ])
  assert.match(workerNotice, /本机暂无可用的执行器承接工单 T-5/)
  assert.match(workerNotice, /会话已绑定到其他执行器/)
  assert.match(workerNotice, /本机执行器不满足所需能力级别/)
  assert.doesNotMatch(workerNotice, /pinned_elsewhere|class_not_satisfied/)
})

test('ticket lifecycle 409 routes attach machine-readable error codes while preserving CLI error text', async () => {
  const user = { login: 'alice', admin: true, token: 't', createdAt: 0 }
  const stubDeps = {
    queries: {
      listClientThreads: () => ['gui:req-1'],
    },
    reopenTicket: () => 'open',
    stopTicket: () => 'ended',
    retryTicket: (_id: string) => 'busy',
    closeTicket: () => 'ended',
  } as unknown as ClientApiDeps

  const reopenRes = await ticketRoutes.reopen.run(stubDeps, user, {
    ticketId: 'T-1',
    text: 'continue',
  })
  assert.deepEqual(reopenRes, {
    status: 409,
    error: 'that ticket is still open; use superagent reply',
    code: 'TICKET_ALREADY_OPEN',
  })

  const stopRes = await ticketRoutes.stop.run(stubDeps, user, { ticketId: 'T-1' })
  assert.deepEqual(stopRes, {
    status: 409,
    error: 'that ticket has already ended',
    code: 'TICKET_ALREADY_ENDED',
  })

  const retryBusyRes = await ticketRoutes.retry.run(stubDeps, user, { ticketId: 'T-1' })
  assert.deepEqual(retryBusyRes, {
    status: 409,
    error: 'that ticket is already running or queued',
    code: 'TICKET_BUSY',
  })

  const retryEndedDeps = { ...stubDeps, retryTicket: () => 'ended' } as unknown as ClientApiDeps
  const retryEndedRes = await ticketRoutes.retry.run(retryEndedDeps, user, { ticketId: 'T-1' })
  assert.deepEqual(retryEndedRes, {
    status: 409,
    error: 'that ticket has already ended',
    code: 'TICKET_ALREADY_ENDED',
  })

  const closeRes = await ticketRoutes.close.run(stubDeps, user, { ticketId: 'T-1' })
  assert.deepEqual(closeRes, {
    status: 409,
    error: 'that ticket has already ended',
    code: 'TICKET_ALREADY_ENDED',
  })
})
