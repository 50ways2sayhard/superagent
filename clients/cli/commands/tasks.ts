// Giving the agents work and talking to them: ask, reply, messages, stop, close.
import { randomUUID } from 'node:crypto'
import { constants as fsConstants, closeSync, mkdirSync, openSync, writeSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { type Client, UsageError } from '../client.ts'
import { confirmAction } from '../confirm.ts'
import {
  formatTimestamp,
  line,
  normalizePlanRef,
  parseTimeoutSeconds,
  print,
  printActivity,
  printMessage,
} from '../format.ts'
import type { Opts } from '../options.ts'
import { runWatchLoop } from '../watch.ts'
import type { ProposalCard, ProposalReceipt, QuestionCard } from './governance.ts'
import { tickets } from './inspect.ts'
import {
  buildExternalIssuePrompt,
  resolveExternalIssueByRef,
  toExternalIssueRef,
} from './issue-ref.ts'

const PIPED_STDIN_IDLE_MS = 100

async function readPipedStdin(opts: { hasPositional: boolean }): Promise<string> {
  if (process.stdin.isTTY || process.stdin.readableEnded) return ''
  return new Promise<string>((resolve, reject) => {
    const chunks: Buffer[] = []
    let receivedData = false
    let settled = false
    let idleTimer: ReturnType<typeof setTimeout> | undefined

    const cleanup = () => {
      if (idleTimer) clearTimeout(idleTimer)
      process.stdin.off('data', onData)
      process.stdin.off('end', onEnd)
      process.stdin.off('error', onError)
    }

    const finish = (value: string) => {
      if (settled) return
      settled = true
      cleanup()
      resolve(value)
    }

    const onData = (chunk: Buffer | string) => {
      receivedData = true
      if (idleTimer) {
        clearTimeout(idleTimer)
        idleTimer = undefined
      }
      chunks.push(typeof chunk === 'string' ? Buffer.from(chunk, 'utf8') : chunk)
    }

    const onEnd = () => {
      finish(Buffer.concat(chunks).toString('utf8'))
    }

    const onError = (err: Error) => {
      if (settled) return
      settled = true
      cleanup()
      reject(err)
    }

    process.stdin.on('data', onData)
    process.stdin.on('end', onEnd)
    process.stdin.on('error', onError)
    process.stdin.resume()

    if (opts.hasPositional) {
      idleTimer = setTimeout(() => {
        if (receivedData) return
        process.stdin.pause()
        process.stdin.unref?.()
        finish('')
      }, PIPED_STDIN_IDLE_MS)
      idleTimer.unref?.()
    }
  })
}

async function resolvePromptText(words: string[], usage: string): Promise<string> {
  const positional = words.join(' ').trim()
  const piped = (await readPipedStdin({ hasPositional: positional.length > 0 })).trim()
  const text = positional && piped ? `${positional}\n\n${piped}` : positional || piped
  if (!text) throw new UsageError(usage)
  return text
}

interface PlanMessageResponse {
  ok: true
  planId: number
  sessionId?: string
  messageId?: number
  routedTo: string
}

interface PlanActivityEntry {
  id: number
  planId: number
  turnId: string
  kind: string
  text: string
  at: number
}

async function fetchInitialPlanActivityCursor(
  api: Client,
  planRef: number | string,
): Promise<number> {
  try {
    const res = await api.call<{ items?: PlanActivityEntry[] }>('plans/activity', {
      planId: planRef,
      after: 0,
    })
    return res.items?.at(-1)?.id ?? 0
  } catch {
    return 0
  }
}

async function watchPlanTurn(
  api: Client,
  o: Opts,
  sendRes: PlanMessageResponse,
  initialActivityCursor: number,
  timeoutSec: number,
  rawTimeout: string,
): Promise<number> {
  const { planId } = sendRes
  const planScope = `plan:${planId}`
  if (!o.json) {
    console.log(
      line([planScope, 'sent'], {
        session: sendRes.sessionId,
        message: sendRes.messageId,
      }),
    )
  }

  let activityCursor = initialActivityCursor
  let convCursor = typeof sendRes.messageId === 'number' ? sendRes.messageId : 0
  let seenReply = false
  const collectedReplies: CliConversationItem[] = []
  const collectedActivity: PlanActivityEntry[] = []

  const processConversationItems = (items: CliConversationItem[], cursor?: number) => {
    for (const item of items) {
      if (item.id > convCursor) convCursor = item.id
      if (item.speaker !== 'user') {
        seenReply = true
        if (o.json) collectedReplies.push(item)
        else printConversationItem(item)
      }
    }
    if (typeof cursor === 'number' && cursor > convCursor) {
      convCursor = cursor
    }
  }

  return runWatchLoop({
    timeoutMs: timeoutSec * 1000,
    onInterrupt: () =>
      `\nDetached from ${planScope}. Follow again with: superagent plan activity ${planId} --follow`,
    onTimeout: () =>
      `${planScope} still active after ${rawTimeout}; resume with: superagent plan activity ${planId} --follow`,
    step: async (ctx) => {
      const actRes = await api.call<{ items?: PlanActivityEntry[] }>(
        'plans/activity',
        { planId, after: activityCursor },
        { signal: ctx.signal },
      )
      for (const item of actRes.items ?? []) {
        if (item.id > activityCursor) activityCursor = item.id
        if (o.json) collectedActivity.push(item)
        else printActivity(planScope, item)
      }

      const convNow = await api.call<{ items?: CliConversationItem[]; cursor?: number }>(
        'conversation',
        { to: planScope, after: convCursor, waitMs: 0 },
        { signal: ctx.signal },
      )
      processConversationItems(convNow.items ?? [], convNow.cursor)

      const detailRes = await api.call<{ plan?: { sessionActive?: boolean } }>(
        'plans/detail',
        { planId },
        { signal: ctx.signal },
      )
      const sessionActive = Boolean(detailRes.plan?.sessionActive)

      if (seenReply && !sessionActive) {
        if (o.json) {
          print({
            ...sendRes,
            messages: collectedReplies,
            activity: collectedActivity,
            sessionActive: false,
          })
        }
        return { done: true, exitCode: 0 }
      }

      const waitMs = Math.min(500, ctx.remainingMs())
      if (waitMs <= 0) {
        return { done: false }
      }

      const pollStart = Date.now()
      const convWait = await api.call<{ items?: CliConversationItem[]; cursor?: number }>(
        'conversation',
        { to: planScope, after: convCursor, waitMs },
        { signal: ctx.signal },
      )
      const waitedItems = convWait.items ?? []
      processConversationItems(waitedItems, convWait.cursor)

      const elapsedMs = Date.now() - pollStart
      if (waitedItems.length === 0 && elapsedMs < 100) {
        return { done: false, delayMs: Math.min(200, ctx.remainingMs()) }
      }
      return { done: false }
    },
  })
}

export async function ask(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (o.plan && o.to) {
    throw new UsageError('pass either --plan <id|slug> or --to <target>, not both')
  }
  const toPlanMatch = o.to ? /^plan:(\d+)$/.exec(o.to.trim()) : null
  const isPlanChannel = Boolean(o.plan) || Boolean(toPlanMatch)
  if (isPlanChannel) {
    const unsupported: string[] = []
    if (o.scope) unsupported.push('--scope')
    if (o['main-session']) unsupported.push('--main-session')
    if (o.file?.length) unsupported.push('--file')
    if (o.role) unsupported.push('--role')
    if (o.issue) unsupported.push('--issue')
    if (o.backlog) unsupported.push('--backlog')
    if (unsupported.length > 0) {
      throw new UsageError(`${unsupported.join(', ')} cannot be used when messaging a plan session`)
    }
  }
  const rawTimeout = o.timeout ?? '3600'
  const timeoutSec = isPlanChannel && o.wait ? parseTimeoutSeconds(rawTimeout) : 0
  let text: string
  let externalIssue: ReturnType<typeof toExternalIssueRef> | undefined
  const inferredScope = o.scope
  if (o.issue) {
    const detail = await resolveExternalIssueByRef(api, o.issue, { project: o.scope })
    externalIssue = toExternalIssueRef(detail)
    const positional = rest.join(' ').trim()
    const piped = (await readPipedStdin({ hasPositional: true })).trim()
    const extra = positional && piped ? `${positional}\n\n${piped}` : positional || piped
    text = buildExternalIssuePrompt(detail, extra)
  } else {
    text = await resolvePromptText(rest, 'superagent ask <task...>')
  }
  const files = o.file?.length ? o.file : undefined
  const role = o.role?.trim() || undefined
  if (o.plan) {
    const planRef = normalizePlanRef(o.plan)
    const initialActivityCursor = o.wait ? await fetchInitialPlanActivityCursor(api, planRef) : 0
    const res = await api.call<PlanMessageResponse>('plans/message', {
      planId: planRef,
      text,
      requestId: randomUUID(),
    })
    if (o.wait) {
      return watchPlanTurn(api, o, res, initialActivityCursor, timeoutSec, rawTimeout)
    }
    if (o.json) return print(res)
    console.log(
      line([`plan:${res.planId}`, 'sent'], {
        session: res.sessionId,
        message: res.messageId,
      }),
    )
    return 0
  }
  if (o['main-session'] || o.to) {
    const initialActivityCursor =
      toPlanMatch && o.wait ? await fetchInitialPlanActivityCursor(api, Number(toPlanMatch[1])) : 0
    const res = await api.call('instruct', {
      text,
      requestId: randomUUID(),
      ...(inferredScope ? { scope: inferredScope } : {}),
      ...(o.to ? { to: o.to } : {}),
      ...(files ? { files } : {}),
      ...(role ? { role } : {}),
      ...(o.backlog ? { startMode: 'backlog' } : {}),
      ...(externalIssue ? { externalIssue } : {}),
    })
    if (res.routedTo === 'plan_session') {
      if (o.wait) {
        return watchPlanTurn(
          api,
          o,
          res as PlanMessageResponse,
          initialActivityCursor,
          timeoutSec,
          rawTimeout,
        )
      }
      if (o.json) return print(res)
      console.log(
        line([`plan:${res.planId}`, 'sent'], {
          session: res.sessionId,
          message: res.messageId,
        }),
      )
      return 0
    }
    return submit(api, o, res)
  }
  return submit(
    api,
    o,
    await api.call('ask', {
      text,
      requestId: randomUUID(),
      ...(inferredScope ? { scope: inferredScope } : {}),
      ...(files ? { files } : {}),
      ...(role ? { role } : {}),
      ...(o.backlog ? { startMode: 'backlog' } : {}),
      ...(externalIssue ? { externalIssue } : {}),
    }),
  )
}

export async function ticket(api: Client, o: Opts, rest: string[]): Promise<number> {
  const [sub, ...args] = rest
  if (!sub || sub === 'list') return tickets(api, o, args)
  if (sub === 'reply') return reply(api, o, args)
  if (sub === 'retry') return retry(api, o, args)
  if (sub === 'stop') return stop(api, o, args)
  if (sub === 'close') return close(api, o, args)
  if (sub === 'archive') return archive(api, o, args)
  if (sub === 'unarchive') return unarchive(api, o, args)
  if (sub === 'reopen') return reopen(api, o, args)
  if (sub === 'messages') return messages(api, o, args)
  if (sub === 'checkpoints') return checkpoints(api, o, args)
  if (sub === 'rewind') return rewind(api, o, args)
  if (sub === 'export') return exportTicket(api, o, args)
  throw new UsageError(
    `unknown ticket subcommand "${sub}" (expected list, reply, retry, stop, close, archive, unarchive, reopen, messages, checkpoints, rewind, or export)`,
  )
}

interface TranscriptExportResponse {
  markdown: string
  suggestedFilename: string
  messageCount: number
  truncated?: boolean
}

function writeTranscriptExport(res: TranscriptExportResponse, o: Opts): number {
  const content = res.markdown.endsWith('\n') ? res.markdown : `${res.markdown}\n`
  if (o.output !== undefined) {
    const rawOut = o.output.trim()
    if (!rawOut || rawOut.includes('\0')) {
      throw new UsageError('invalid --output path')
    }
    const targetPath = resolve(rawOut)
    mkdirSync(dirname(targetPath), { recursive: true })
    const flags =
      fsConstants.O_WRONLY |
      fsConstants.O_CREAT |
      fsConstants.O_TRUNC |
      (fsConstants.O_NOFOLLOW ?? 0)
    let fd: number
    try {
      fd = openSync(targetPath, flags, 0o600)
    } catch (err) {
      const code = (err as NodeJS.ErrnoException)?.code
      if (code === 'ELOOP' || code === 'EMLINK') {
        throw new UsageError(`refusing to write --output through symlink: ${targetPath}`)
      }
      throw err
    }
    try {
      const buf = Buffer.from(content, 'utf8')
      let offset = 0
      while (offset < buf.length) {
        offset += writeSync(fd, buf, offset, buf.length - offset)
      }
    } finally {
      closeSync(fd)
    }
    if (o.json) return print({ ...res, writtenPath: targetPath })
    console.log(targetPath)
    return 0
  }
  if (o.json) return print(res)
  process.stdout.write(content)
  return 0
}

export async function exportTicket(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length !== 1 || !rest[0]?.trim()) {
    throw new UsageError(
      'superagent ticket export <ticket> [--output <path>] [--no-timestamps] [--no-tool-summaries] [--json]',
    )
  }
  const ticketId = rest[0].trim()
  const res = await api.call<TranscriptExportResponse>('tickets/export', {
    ticketId,
    ...(o['no-timestamps'] ? { includeTimestamps: false } : {}),
    ...(o['no-tool-summaries'] ? { includeToolSummaries: false } : {}),
  })
  return writeTranscriptExport(res, o)
}

export async function exportConversation(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length > 0) {
    throw new UsageError(
      'superagent conversation export [--output <path>] [--to <scope>] [--no-timestamps] [--no-tool-summaries] [--json]',
    )
  }
  const res = await api.call<TranscriptExportResponse>('conversation/export', {
    ...(o.to?.trim() ? { to: o.to.trim() } : {}),
    ...(o['no-timestamps'] ? { includeTimestamps: false } : {}),
    ...(o['no-tool-summaries'] ? { includeToolSummaries: false } : {}),
  })
  return writeTranscriptExport(res, o)
}

export async function instruct(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length === 0) throw new UsageError('superagent instruct <text...>')
  const text = rest.join(' ').trim()
  if (!text) throw new Error('text is empty')
  return submit(
    api,
    o,
    await api.call('instruct', {
      text,
      requestId: randomUUID(),
      ...(o.scope ? { scope: o.scope } : {}),
    }),
  )
}

interface CliUiActionLink {
  kind: string
  label: string
  payload?: Record<string, unknown>
}

interface CliConversationItem {
  id: number
  speaker: string
  author: string
  ticketId?: string
  text: string
  at: number
  proposalCard?: ProposalCard
  proposalCards?: ProposalCard[]
  questionCard?: QuestionCard
  actionReceipts?: ProposalReceipt[]
  uiLinks?: CliUiActionLink[]
}

function collectProposalCards(item: CliConversationItem): ProposalCard[] {
  const seen = new Set<string>()
  const out: ProposalCard[] = []
  const push = (card: ProposalCard | undefined) => {
    if (!card?.proposalId || seen.has(card.proposalId)) return
    seen.add(card.proposalId)
    out.push(card)
  }
  if (item.proposalCards?.length) {
    for (const card of item.proposalCards) push(card)
  }
  push(item.proposalCard)
  return out
}

function formatUiLinkDetail(link: CliUiActionLink): string | undefined {
  const payload = link.payload ?? {}
  const str = (key: string): string | undefined => {
    const val = payload[key]
    return typeof val === 'string' && val.trim() ? val.trim() : undefined
  }
  const path = str('path')
  if (path) return path
  const ticketId = str('ticketId')
  if (ticketId) return ticketId
  if (typeof payload.planId === 'number') return `plan #${payload.planId}`
  const slug = str('slug')
  if (slug) return slug
  const section = str('section')
  if (section) return section
  return undefined
}

function printConversationItem(item: CliConversationItem): void {
  console.log(
    `[${formatTimestamp(item.at)}] ${item.author}${item.ticketId ? ` (${item.ticketId})` : ''}: ${item.text}`,
  )
  for (const p of collectProposalCards(item)) {
    console.log(
      `  [proposal] ${line([p.proposalId, p.status, `${p.domain}.${p.action}`], {
        risk: p.riskLevel,
        ticket: p.sourceTicketId,
        summary: p.summary,
      })}`,
    )
    if (p.status === 'pending') {
      console.log(
        `    next: superagent proposal confirm ${p.proposalId} | superagent proposal cancel ${p.proposalId}`,
      )
    }
  }
  if (item.questionCard) {
    const q = item.questionCard
    console.log(
      `  [question] ${line([q.questionId, q.status], {
        title: q.title,
        ticket: q.ticketId,
        plan: q.planId,
        role: q.role,
      })}`,
    )
    for (const qi of q.questions ?? []) {
      console.log(`    [${qi.id}] ${qi.prompt}${qi.multiSelect ? ' (multi-select)' : ''}`)
      for (const opt of qi.options ?? []) {
        const label = opt.label && opt.label !== opt.key ? opt.label : opt.key
        console.log(`      - ${opt.key}: ${label}${opt.description ? ` — ${opt.description}` : ''}`)
      }
    }
    if (q.status === 'pending') {
      console.log(`    next: superagent question answer ${q.questionId}`)
    }
  }
  for (const r of item.actionReceipts ?? []) {
    console.log(
      `  [receipt] ${line([`${r.domain}.${r.action}`], {
        target: r.target,
        proposal: r.proposalId,
        summary: r.summary,
      })}`,
    )
  }
  for (const u of item.uiLinks ?? []) {
    const label = u.label?.trim() || u.kind
    const detail = formatUiLinkDetail(u)
    const suffix = detail && detail !== label ? ` (${detail})` : ''
    console.log(`  [link] [${u.kind}] ${label}${suffix}`)
  }
}

async function printWaitingBlockers(api: Client, ticketId: string): Promise<void> {
  const [qRes, pRes] = await Promise.all([
    api
      .call<{ questions?: QuestionCard[] }>('questions', { status: 'pending', ticketId })
      .catch(() => ({ questions: [] as QuestionCard[] })),
    api
      .call<{ proposals?: ProposalCard[] }>('proposals', { status: 'pending' })
      .catch(() => ({ proposals: [] as ProposalCard[] })),
  ])
  const pendingQuestions = (qRes.questions ?? []).filter(
    (q) => q.status === 'pending' && (!q.ticketId || q.ticketId === ticketId),
  )
  const pendingProposals = (pRes.proposals ?? []).filter(
    (p) => p.status === 'pending' && p.sourceTicketId === ticketId,
  )
  for (const q of pendingQuestions) {
    console.log(
      `  waiting on question ${line([q.questionId], {
        title: q.title,
        role: q.role,
      })}`,
    )
    console.log(`    next: superagent question answer ${q.questionId}`)
  }
  for (const p of pendingProposals) {
    console.log(
      `  waiting on proposal ${line([p.proposalId, `${p.domain}.${p.action}`], {
        risk: p.riskLevel,
        summary: p.summary,
      })}`,
    )
    console.log(
      `    next: superagent proposal confirm ${p.proposalId} | superagent proposal cancel ${p.proposalId}`,
    )
  }
}

export async function conversation(api: Client, o: Opts, rest: string[] = []): Promise<number> {
  if (rest.length > 0) {
    if (rest[0] === 'export') {
      return exportConversation(api, o, rest.slice(1))
    }
    throw new UsageError(
      `unknown conversation subcommand "${rest[0]}" (expected export, or omit for main session stream)`,
    )
  }
  if (!o.follow) {
    const r = await api.call('conversation', { after: 0 })
    if (o.json) return print(r.items)
    const items = r.items as CliConversationItem[]
    for (const item of items) {
      printConversationItem(item)
    }
    if (items.length === 0 && process.stdout.isTTY) console.log('No conversation messages yet.')
    return 0
  }

  const rawTimeout = o.timeout ?? '3600'
  const timeoutSec = parseTimeoutSeconds(rawTimeout)
  let cursor = 0
  return runWatchLoop({
    timeoutMs: timeoutSec * 1000,
    onInterrupt: () => {
      if (o.json) {
        console.log(
          JSON.stringify({
            ok: false,
            status: 'interrupted',
            cursor,
            error: 'interrupted while following conversation',
          }),
        )
        return
      }
      return '\nDetached from conversation. Follow again with: superagent conversation --follow'
    },
    onTimeout: () => {
      if (o.json) {
        console.log(
          JSON.stringify({
            ok: false,
            status: 'timeout',
            cursor,
            error: `timed out after ${rawTimeout} while following conversation`,
          }),
        )
        return
      }
      return `timed out after ${rawTimeout}; resume with: superagent conversation --follow`
    },
    step: async (ctx) => {
      const r = await api.call(
        'conversation',
        { after: cursor, waitMs: Math.min(20_000, ctx.remainingMs()) },
        { signal: ctx.signal },
      )
      for (const item of r.items as CliConversationItem[]) {
        if (o.json) console.log(JSON.stringify(item))
        else printConversationItem(item)
      }
      cursor = r.cursor
      return { done: false }
    },
  })
}

export async function reply(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length < 1) throw new UsageError('superagent ticket reply <ticket> <text...>')
  const [ticketId, ...words] = rest
  const text = await resolvePromptText(words, 'superagent ticket reply <ticket> <text...>')
  const files = o.file?.length ? o.file : undefined
  const role = o.role?.trim() || undefined
  return submit(
    api,
    o,
    await api.call('reply', {
      ticketId,
      text,
      requestId: randomUUID(),
      ...(files ? { files } : {}),
      ...(role ? { role } : {}),
    }),
  )
}

export async function reopen(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length < 2) throw new UsageError('superagent ticket reopen <ticket> <text...>')
  const [ticketId, ...words] = rest
  const text = words.join(' ').trim()
  if (!text) throw new Error('say what to do next')
  return submit(api, o, await api.call('reopen', { ticketId, text, requestId: randomUUID() }))
}

export async function messages(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length !== 1) throw new UsageError('superagent ticket messages <ticket> [--follow]')
  const ticketId = rest[0]
  const rawTimeout = o.timeout ?? '3600'
  const timeoutSec = o.follow ? parseTimeoutSeconds(rawTimeout) : 0
  const initial = await api.call('messages', { ticketId })
  const initialMsgs = initial.messages as { id: number; body: string; at: number }[]
  if (!o.follow) {
    if (o.json) return print(initialMsgs)
    if (initialMsgs.length === 0) {
      if (process.stdout.isTTY) console.log(`No messages yet for ${ticketId}.`)
      return 0
    }
    for (const m of initialMsgs) printMessage(ticketId, m)
    return 0
  }

  for (const m of initialMsgs) {
    if (o.json) console.log(JSON.stringify(m))
    else printMessage(ticketId, m)
  }
  const cursor = initialMsgs.at(-1)?.id ?? 0
  const activityCursor = (initial.activity as { id?: number }[] | undefined)?.at(-1)?.id ?? 0
  return watchTicketUpdates(api, o, {
    ticketId,
    cursor,
    activityCursor,
    timeoutSec,
    rawTimeout,
  })
}

export async function stop(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length !== 1)
    throw new UsageError('superagent ticket stop <ticket> [--reason "<why>"] [--yes]')
  const ticketId = rest[0]
  const confirmed = await confirmAction({
    yes: o.yes,
    json: o.json,
    prompt: `Stop active work on ticket ${ticketId}?`,
    nonInteractiveMessage: `Refusing to stop ticket ${ticketId} without confirmation; re-run with --yes to proceed.`,
    jsonData: { ticketId },
  })
  if (!confirmed) return 1
  const res = await api.call('stop', { ticketId, ...(o.reason ? { reason: o.reason } : {}) })
  if (o.json) return print(res)
  console.log(`${ticketId}  stopped (ticket stays open; reply anytime to continue)`)
  return 0
}

export async function retry(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length !== 1)
    throw new UsageError(
      'superagent ticket retry <ticket> [--fresh] [--profile <id>] [--wait] [--timeout <duration>]',
    )
  const ticketId = rest[0]
  const rawTimeout = o.timeout ?? '3600'
  const timeoutSec = o.wait ? parseTimeoutSeconds(rawTimeout) : 0
  const res = await api.call('retry', {
    ticketId,
    ...(o.fresh ? { fresh: true } : {}),
    ...(o.profile ? { profile: o.profile } : {}),
  })
  if (!o.wait) {
    if (o.json) return print(res)
    console.log(`${ticketId}  retried (${res.phase ?? 'working'})`)
    return 0
  }

  const cursor = typeof res.cursor === 'number' ? res.cursor : 0
  const activityCursor = typeof res.activityCursor === 'number' ? res.activityCursor : 0
  const initialPhase = typeof res.phase === 'string' ? res.phase : undefined
  if (!o.json) console.log(`${ticketId}  retried (${res.phase ?? 'working'})`)
  return watchTicketUpdates(api, o, {
    ticketId,
    cursor,
    activityCursor,
    initialPhase,
    timeoutSec,
    rawTimeout,
  })
}

async function watchTicketUpdates(
  api: Client,
  o: Opts,
  params: {
    ticketId: string
    cursor: number
    activityCursor: number
    initialPhase?: string
    timeoutSec: number
    rawTimeout: string
  },
): Promise<number> {
  const { ticketId, timeoutSec, rawTimeout } = params
  let cursor = params.cursor
  let activityCursor = params.activityCursor
  let lastPhase = params.initialPhase
  return runWatchLoop({
    timeoutMs: timeoutSec * 1000,
    onInterrupt: () => {
      if (o.json) {
        console.log(
          JSON.stringify({
            ok: false,
            status: 'interrupted',
            ticketId,
            ...(lastPhase ? { phase: lastPhase } : {}),
            cursor,
            error: `interrupted while following ${ticketId}`,
          }),
        )
        return
      }
      return `\nDetached from ${ticketId}. Follow again with: superagent ticket messages ${ticketId} --follow`
    },
    onTimeout: () => {
      if (o.json) {
        console.log(
          JSON.stringify({
            ok: false,
            status: 'timeout',
            ticketId,
            ...(lastPhase ? { phase: lastPhase } : {}),
            cursor,
            error: `timed out after ${rawTimeout} while following ${ticketId}`,
          }),
        )
        return
      }
      return `still ${lastPhase ?? 'waiting'} after ${rawTimeout}; resume with: superagent ticket messages ${ticketId} --follow`
    },
    step: async (ctx) => {
      const u = await api.call(
        'updates',
        {
          ref: ticketId,
          after: cursor,
          ...(!o.json ? { activityAfter: activityCursor } : {}),
          waitMs: Math.min(20_000, ctx.remainingMs()),
        },
        { signal: ctx.signal },
      )
      if (u.phase) lastPhase = u.phase
      if (!o.json && Array.isArray(u.activity)) {
        for (const a of u.activity as { id: number; kind: string; text: string; at: number }[]) {
          printActivity(ticketId, a)
        }
      }
      if (typeof u.activityCursor === 'number') activityCursor = u.activityCursor
      for (const m of u.messages as { id: number; body: string; at: number }[]) {
        if (o.json) console.log(JSON.stringify(m))
        else printMessage(ticketId, m)
      }
      cursor = u.cursor
      if (u.settled) {
        if (!o.json) {
          console.log(`${ticketId}  ${u.phase}`)
          if (u.phase === 'person/waiting') {
            await printWaitingBlockers(api, ticketId)
          }
        }
        return {
          done: true,
          exitCode: ['person/failed', 'person/blocked'].includes(u.phase) ? 1 : 0,
        }
      }
      return { done: false }
    },
  })
}

export async function close(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length !== 1)
    throw new UsageError('superagent ticket close <ticket> [--reason "<why>"] [--yes]')
  const ticketId = rest[0]
  if (!o.yes) {
    let target: { id: string; phase: string } | undefined
    let lookupError: string | undefined
    try {
      const { tickets } = await api.call('tickets', { ticketIds: [ticketId] })
      target = (tickets as { id: string; phase: string }[]).find((t) => t.id === ticketId)
    } catch (err) {
      lookupError = err instanceof Error ? err.message : String(err)
    }
    if (lookupError !== undefined) {
      const confirmed = await confirmAction({
        yes: o.yes,
        json: o.json,
        details: [
          `warning: could not verify whether ${ticketId} has active work (${lookupError}).`,
        ],
        prompt: `Close ${ticketId} anyway?`,
        nonInteractiveMessage: `Could not verify whether ${ticketId} has active work (${lookupError}); re-run with --yes to close it anyway.`,
        jsonData: { ticketId, lookupError },
      })
      if (!confirmed) return 1
    } else if (target && (target.phase === 'working' || target.phase === 'working/queued')) {
      const confirmed = await confirmAction({
        yes: o.yes,
        json: o.json,
        prompt: `${ticketId} is currently ${target.phase}. Stop active work and close it?`,
        nonInteractiveMessage: `${ticketId} is currently ${target.phase}; re-run with --yes to stop active work and close it.`,
        jsonData: { ticketId, phase: target.phase },
      })
      if (!confirmed) return 1
    }
  }
  await api.call('close', { ticketId, reason: o.reason })
  if (o.json) return print({ ticketId, status: 'closed' })
  console.log(`${ticketId}  closed (reopen anytime: superagent ticket reopen ${ticketId} "<next>")`)
  return 0
}

export async function archive(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length !== 1)
    throw new UsageError('superagent ticket archive <ticket> [--reason "<why>"]')
  const ticketId = rest[0]
  await api.call('archive', { ticketId, reason: o.reason })
  if (o.json) return print({ ticketId, status: 'archived' })
  console.log(`${ticketId}  archived`)
  return 0
}

export async function unarchive(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length !== 1) throw new UsageError('superagent ticket unarchive <ticket>')
  const ticketId = rest[0]
  await api.call('unarchive', { ticketId })
  if (o.json) return print({ ticketId, status: 'unarchived' })
  console.log(`${ticketId}  unarchived`)
  return 0
}

interface CliCheckpointView {
  id: string
  ticketId: string
  assignmentId?: string
  ref: string
  kind: 'turn' | 'pre_rewind'
  filesChanged?: boolean
  changedFileCount?: number
  promptSnippet?: string
  createdAt: number
}

interface CliCheckpointsResponse {
  ticketId: string
  isGitWorkspace: boolean
  hasUncommittedChanges: boolean
  checkpoints: CliCheckpointView[]
}

interface CliCheckpointDiffFile {
  path: string
  status: 'added' | 'modified' | 'deleted'
  additions: number
  deletions: number
  binary: boolean
  diff: string
  truncated: boolean
}

interface CliCheckpointDiffResponse {
  ticketId: string
  checkpointId: string
  files: CliCheckpointDiffFile[]
  totalAdditions: number
  totalDeletions: number
  truncated: boolean
}

interface CliRewindResponse {
  ok: true
  ticketId: string
  restoredCheckpoint: CliCheckpointView
  safetyCheckpoint: CliCheckpointView
}

function resolveCheckpointByIdOrPrefix(
  ticketId: string,
  checkpoints: CliCheckpointView[],
  requestedId: string,
): { ok: true; checkpoint: CliCheckpointView } | { ok: false; error: string } {
  const exact = checkpoints.find((cp) => cp.id === requestedId)
  if (exact) return { ok: true, checkpoint: exact }
  const prefixMatches = checkpoints.filter((cp) => cp.id.startsWith(requestedId))
  if (prefixMatches.length === 1) return { ok: true, checkpoint: prefixMatches[0] }
  if (prefixMatches.length > 1) {
    return {
      ok: false,
      error: `${ticketId}: ambiguous checkpoint prefix "${requestedId}" (${prefixMatches.length} matches)`,
    }
  }
  return { ok: false, error: `${ticketId}: checkpoint not found: ${requestedId}` }
}

function formatDiffStatusCode(status: CliCheckpointDiffFile['status']): string {
  if (status === 'added') return 'A'
  if (status === 'deleted') return 'D'
  return 'M'
}

export async function checkpoints(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length !== 1) throw new UsageError('superagent checkpoints <ticket> [--diff <id>]')
  const ticketId = rest[0]
  if (o.diff !== undefined) {
    const requestedId = o.diff.trim()
    if (!requestedId) throw new UsageError('superagent checkpoints <ticket> --diff <checkpointId>')
    const list = await api.call<CliCheckpointsResponse>('tickets/checkpoints', { ticketId })
    if (!list.isGitWorkspace) {
      if (o.json) {
        print({ ok: false, ticketId, error: 'checkpoints require a Git workspace' })
        return 1
      }
      console.error(`${ticketId}: checkpoints require a Git workspace`)
      return 1
    }
    const resolved = resolveCheckpointByIdOrPrefix(ticketId, list.checkpoints, requestedId)
    if (!resolved.ok) {
      if (o.json) {
        print({ ok: false, ticketId, error: resolved.error })
        return 1
      }
      console.error(resolved.error)
      return 1
    }
    const targetId = resolved.checkpoint.id
    const diff = await api.call<CliCheckpointDiffResponse>('tickets/checkpoint-diff', {
      ticketId,
      checkpointId: targetId,
    })
    if (o.json) return print(diff)
    console.log(
      line([ticketId, targetId], {
        files: String(diff.files.length),
        delta: `+${diff.totalAdditions} -${diff.totalDeletions}`,
      }),
    )
    if (diff.files.length === 0) {
      console.log('  (no file changes compared to current workspace)')
      return 0
    }
    for (const f of diff.files) {
      const stats = f.binary ? '(binary)' : `(+${f.additions} -${f.deletions})`
      console.log(`  ${formatDiffStatusCode(f.status)} ${f.path} ${stats}`)
    }
    for (const f of diff.files) {
      console.log('')
      console.log(`--- ${f.path} (${f.status}) ---`)
      if (f.binary) {
        console.log('  [binary file omitted]')
        continue
      }
      if (f.diff) {
        console.log(f.diff)
      }
      if (f.truncated) {
        console.log('  [diff truncated due to size limit]')
      }
    }
    if (diff.truncated) {
      console.log('')
      console.log('Note: unified diff output was truncated to fit the response size cap.')
    }
    return 0
  }

  const res = await api.call<CliCheckpointsResponse>('tickets/checkpoints', { ticketId })
  if (o.json) return print(res)
  if (!res.isGitWorkspace) {
    console.log(`${ticketId}  no checkpoints available (checkpoints require a Git workspace)`)
    return 0
  }
  if (res.checkpoints.length === 0) {
    console.log(`${ticketId}  no checkpoints available yet`)
    return 0
  }
  for (const [idx, cp] of res.checkpoints.entries()) {
    const kindLabel = cp.kind === 'pre_rewind' ? 'pre-rewind' : 'turn'
    const changeLabel =
      typeof cp.changedFileCount === 'number'
        ? cp.changedFileCount === 0
          ? '0 files'
          : `${cp.changedFileCount} ${cp.changedFileCount === 1 ? 'file' : 'files'}`
        : cp.filesChanged === true
          ? 'changed'
          : cp.filesChanged === false
            ? 'unchanged'
            : '-'
    console.log(
      line([`#${idx + 1}`, cp.id, kindLabel, formatTimestamp(cp.createdAt)], {
        files: changeLabel,
        assignment: cp.assignmentId,
        prompt: cp.promptSnippet,
      }),
    )
  }
  return 0
}

export async function rewind(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length < 1 || rest.length > 2) {
    throw new UsageError('superagent rewind <ticket> [checkpointId] [--yes]')
  }
  const [ticketId, requestedId] = rest
  const list = await api.call<CliCheckpointsResponse>('tickets/checkpoints', { ticketId })
  if (!list.isGitWorkspace) {
    if (o.json) {
      print({ ok: false, ticketId, error: 'checkpoints require a Git workspace' })
      return 1
    }
    console.error(`${ticketId}: checkpoints require a Git workspace`)
    return 1
  }
  if (list.checkpoints.length === 0) {
    if (o.json) {
      print({ ok: false, ticketId, error: 'no checkpoints available for this ticket' })
      return 1
    }
    console.error(`${ticketId}: no checkpoints available`)
    return 1
  }

  let target: CliCheckpointView
  if (!requestedId) {
    target = list.checkpoints[0]
  } else {
    const resolved = resolveCheckpointByIdOrPrefix(ticketId, list.checkpoints, requestedId)
    if (!resolved.ok) {
      if (o.json) {
        print({ ok: false, ticketId, error: resolved.error })
        return 1
      }
      console.error(resolved.error)
      return 1
    }
    target = resolved.checkpoint
  }

  if (list.hasUncommittedChanges) {
    const confirmed = await confirmAction({
      yes: o.yes,
      json: o.json,
      prompt: `Workspace for ${ticketId} has uncommitted changes. Save a safety checkpoint and rewind to ${target.id} (${formatTimestamp(target.createdAt)})? This won't touch your git staging area, so re-check \`git status\` afterwards.`,
      nonInteractiveMessage: `Workspace for ${ticketId} has uncommitted changes; re-run with --yes to save a safety checkpoint and rewind to ${target.id}.`,
      jsonData: { ticketId, checkpointId: target.id },
    })
    if (!confirmed) return 1
  }

  const res = await api.call<CliRewindResponse>('tickets/rewind', {
    ticketId,
    checkpointId: target.id,
  })
  if (o.json) return print(res)
  console.log(
    line([ticketId, 'rewound'], {
      restored: res.restoredCheckpoint.id,
      safety: res.safetyCheckpoint.id,
    }),
  )
  return 0
}

// After ask / reply: say what happened, and with --wait follow the ticket until it settles.
export async function submit(
  api: Client,
  o: Opts,
  r: {
    disposition: string
    triggerId: string
    ticketId?: string
    cursor?: number
    activityCursor?: number
    fileWarnings?: string[]
  },
): Promise<number> {
  const rawTimeout = o.timeout ?? '3600'
  const timeoutSec = o.wait ? parseTimeoutSeconds(rawTimeout) : 0
  if (r.fileWarnings?.length) {
    for (const w of r.fileWarnings) console.error(`warning: ${w}`)
  }
  if (['not_admitted', 'filtered'].includes(r.disposition)) {
    const w = await api.call('why', { ref: r.triggerId })
    if (o.json) {
      print({ ...r, ...w })
      return 1
    }
    // The trigger id is how an admin finds this later (`superagent why` / `trace`).
    console.error(
      line([`turned away: ${w.outcome}`], {
        reason: w.reason,
        detail: w.detail,
        trigger: r.triggerId,
      }),
    )
    return 1
  }
  if (!o.wait) {
    if (o.json) return print(r)
    console.log(line([r.ticketId ?? r.triggerId, r.disposition], {}))
    return 0
  }

  const ref = r.ticketId ?? r.triggerId
  let cursor = r.cursor ?? 0
  let activityCursor = r.activityCursor ?? 0
  let announced = false
  let assignee = ''
  let lastTicketId = r.ticketId
  let lastPhase: string | undefined
  const accumulatedMessages: { id?: number; [key: string]: unknown }[] = []
  const seenMessageIds = new Set<number>()
  return runWatchLoop({
    timeoutMs: timeoutSec * 1000,
    onInterrupt: () => {
      const id = lastTicketId ?? ref
      if (o.json) {
        print({
          ok: false,
          status: 'interrupted',
          ...(lastTicketId ? { ticketId: lastTicketId } : { ref }),
          ...(lastPhase ? { phase: lastPhase } : {}),
          cursor,
          messages: accumulatedMessages,
          error: `interrupted while waiting for ${id}`,
        })
        return
      }
      return `\nDetached — ${id} is still running. Follow with 'superagent ticket messages ${id} --follow' or stop with 'superagent ticket stop ${id}'.`
    },
    onTimeout: () => {
      const id = lastTicketId ?? ref
      if (o.json) {
        print({
          ok: false,
          status: 'timeout',
          ...(lastTicketId ? { ticketId: lastTicketId } : { ref }),
          ...(lastPhase ? { phase: lastPhase } : {}),
          cursor,
          messages: accumulatedMessages,
          error: `timed out after ${rawTimeout} while waiting for ${id}`,
        })
        return
      }
      return `still ${lastPhase ?? 'waiting'} after ${rawTimeout}; follow it with: superagent ticket messages ${id} --follow`
    },
    step: async (ctx) => {
      const u = await api.call(
        'updates',
        {
          ref,
          after: cursor,
          ...(!o.json ? { activityAfter: activityCursor } : {}),
          waitMs: Math.min(20_000, ctx.remainingMs()),
        },
        { signal: ctx.signal },
      )
      if (u.ticketId) lastTicketId = u.ticketId
      if (u.phase) lastPhase = u.phase
      if (u.ticketId && !announced && !r.ticketId) {
        if (!o.json) console.log(`ticket ${u.ticketId}`)
        announced = true
      }
      const who = u.assignee ? describeAssignee(u.assignee) : ''
      if (who && who !== assignee) {
        if (!o.json) console.log(`${u.ticketId}  taken by ${who}`)
        assignee = who
      }
      if (!o.json && Array.isArray(u.activity)) {
        for (const a of u.activity as { id: number; kind: string; text: string; at: number }[]) {
          printActivity(u.ticketId ?? lastTicketId ?? 'router', a)
        }
      }
      if (typeof u.activityCursor === 'number') activityCursor = u.activityCursor
      if (o.json) {
        if (Array.isArray(u.messages)) {
          for (const m of u.messages as { id?: number; [key: string]: unknown }[]) {
            if (typeof m.id === 'number') {
              if (seenMessageIds.has(m.id)) continue
              seenMessageIds.add(m.id)
            }
            accumulatedMessages.push(m)
          }
        }
      } else {
        for (const m of u.messages) printMessage(u.ticketId ?? 'router', m)
      }
      cursor = u.cursor
      if (u.settled) {
        const settledJsonPayload = o.json ? { ...u, messages: accumulatedMessages } : undefined
        if (!u.ticketId) {
          if (u.outcome === 'handled_direct') {
            if (o.json) print(settledJsonPayload)
            return { done: true, exitCode: 0 }
          }
          if (o.json) {
            print(settledJsonPayload)
            return { done: true, exitCode: 1 }
          }
          console.error(
            line([`turned away: ${u.outcome}`], {
              reason: u.reason,
              ...(u.detail ? { detail: u.detail } : {}),
              trigger: r.triggerId,
            }),
          )
          return { done: true, exitCode: 1 }
        }
        if (o.json) {
          print(settledJsonPayload)
        } else {
          console.log(`${u.ticketId}  ${u.phase}`)
          if (u.phase === 'person/waiting') {
            await printWaitingBlockers(api, u.ticketId)
          }
        }
        return {
          done: true,
          exitCode: ['person/failed', 'person/blocked'].includes(u.phase) ? 1 : 0,
        }
      }
      return { done: false }
    },
  })
}

function describeAssignee(a: { agent: string; profile?: string }): string {
  return `${a.agent}${a.profile ? ` (profile ${a.profile})` : ''} on the hub`
}
