// Governance workflows: plan, question, and proposal resource commands.
import { createInterface } from 'node:readline/promises'
import { type Client, UsageError } from '../client.ts'
import { PromptInterruptedError, confirmAction } from '../confirm.ts'
import {
  formatTimestamp,
  line,
  normalizePlanRef,
  parseTimeoutSeconds,
  print,
  printActivity,
} from '../format.ts'
import type { Opts } from '../options.ts'
import { runWatchLoop } from '../watch.ts'

export { PromptInterruptedError }

interface PlanSummary {
  id: number
  slug: string
  title: string
  summary?: string
  status: string
  project?: string
  initiator?: string
  version?: number
  stepCount: number
  completedTaskCount: number
  totalTaskCount: number
  backlogTaskCount: number
  needsAttentionCount: number
  archivedAt?: number
}

interface PlanStep {
  stepKey: string
  order: number
  title: string
  description?: string
  role?: string
  dependsOn: string[]
  ticketId?: string
  ticketPhase?: string
}

interface PlanDetail extends PlanSummary {
  bodyMarkdown?: string
  completionSummary?: string
  steps: PlanStep[]
  tasks?: { id: string; phase: string; title?: string }[]
}

interface PlanExecuteResponse {
  plan: PlanDetail
  createdTicketIds: string[]
  startedTicketIds: string[]
  backlogTicketIds: string[]
}

interface PlanActivityEntry {
  id: number
  planId: number
  turnId: string
  kind: string
  text: string
  at: number
}

interface PlanExportResult {
  planId: number
  slug: string
  markdown: string
  suggestedFilename: string
  writtenPath?: string
}

export interface QuestionOption {
  key: string
  label?: string
  description?: string
}

export interface QuestionItem {
  id: string
  prompt: string
  multiSelect?: boolean
  options?: QuestionOption[]
  freeTextPlaceholder?: string
}

export interface QuestionAnswer {
  questionId: string
  selectedKeys?: string[]
  text?: string
}

export interface QuestionCard {
  questionId: string
  callerKind?: string
  targetKind?: string
  role?: string
  ticketId?: string
  planId?: number
  planSlug?: string
  title?: string
  context?: string
  questions: QuestionItem[]
  status: string
  answers?: QuestionAnswer[]
  answeredBy?: string
  answeredAt?: number
  createdAt?: number
}

export interface ProposalCard {
  proposalId: string
  domain: string
  action: string
  riskLevel: string
  status: string
  summary: string
  sourceTicketId?: string
  createdAt?: number
  expiresAt?: number
  resolvedAt?: number
  resolvedBy?: string
}

export interface ProposalReceipt {
  domain: string
  action: string
  target?: string
  summary: string
  proposalId?: string
}

function parsePositiveInt(raw: string | undefined, flag: string): number | undefined {
  if (raw === undefined) return undefined
  const n = Number(raw)
  if (!Number.isInteger(n) || n <= 0) {
    throw new UsageError(`invalid ${flag} "${raw}" (expected positive integer)`)
  }
  return n
}

function parseNonNegativeInt(raw: string | undefined, flag: string): number {
  if (raw === undefined) return 0
  const trimmed = raw.trim()
  if (!trimmed) {
    throw new UsageError(`invalid ${flag} "${raw}" (expected non-negative integer)`)
  }
  const n = Number(trimmed)
  if (!Number.isInteger(n) || n < 0) {
    throw new UsageError(`invalid ${flag} "${raw}" (expected non-negative integer)`)
  }
  return n
}

async function confirmPrompt(question: string): Promise<boolean> {
  const rl = createInterface({ input: process.stdin, output: process.stderr })
  try {
    const answer = await rl.question(question)
    return /^y(es)?$/i.test(answer.trim())
  } catch (err) {
    if (
      (err instanceof Error && err.name === 'AbortError') ||
      (err as NodeJS.ErrnoException)?.code === 'ERR_USE_AFTER_CLOSE'
    ) {
      return false
    }
    throw err
  } finally {
    rl.close()
  }
}

function parseCsv(raw: string | undefined): string[] | undefined {
  if (raw === undefined) return undefined
  const items = raw
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean)
  return items.length > 0 ? items : undefined
}

function parsePlanIdFlag(raw: string | undefined, flag: string): number | undefined {
  if (raw === undefined) return undefined
  const ref = normalizePlanRef(raw)
  if (typeof ref !== 'number' || !Number.isInteger(ref) || ref <= 0) {
    throw new UsageError(`invalid ${flag} "${raw}" (expected positive integer or P-<id>)`)
  }
  return ref
}

export async function plan(api: Client, o: Opts, rest: string[]): Promise<number> {
  const [sub, ...args] = rest
  if (!sub || sub === 'list') {
    if (args.length > 0) {
      throw new UsageError(
        'superagent plan list [--project <name>] [--status <status>] [--all] [--limit <n>] [--json]',
      )
    }
    const limit = parsePositiveInt(o.limit, '--limit')
    const res = await api.call<{ plans: PlanSummary[] }>('plans', {
      ...(o.project ? { project: o.project } : {}),
      ...(o.status ? { status: o.status } : {}),
      ...(o.all ? { includeArchived: true } : {}),
    })
    const plans = limit !== undefined ? res.plans.slice(0, limit) : res.plans
    if (o.json) return print(plans)
    if (plans.length === 0) {
      if (process.stdout.isTTY) console.log('No plans.')
      return 0
    }
    for (const p of plans) {
      const total = p.totalTaskCount || p.stepCount
      console.log(
        line([String(p.id), p.status, p.slug], {
          title: p.title,
          project: p.project,
          progress: total > 0 ? `${p.completedTaskCount}/${total}` : undefined,
          backlog: p.backlogTaskCount > 0 ? p.backlogTaskCount : undefined,
          attention: p.needsAttentionCount > 0 ? p.needsAttentionCount : undefined,
        }),
      )
    }
    return 0
  }

  if (sub === 'show') {
    if (args.length !== 1) throw new UsageError('superagent plan show <id|slug> [--json]')
    const res = await api.call<{ plan: PlanDetail }>('plans/detail', {
      planId: normalizePlanRef(args[0]),
    })
    if (o.json) return print(res.plan)
    const p = res.plan
    console.log(
      line([`plan ${p.id}`, p.status, p.slug], {
        project: p.project,
        initiator: p.initiator,
        version: p.version,
      }),
    )
    console.log(`  title: ${p.title}`)
    if (p.summary) console.log(`  summary: ${p.summary}`)
    if (p.steps.length > 0) {
      console.log('  steps:')
      for (const s of p.steps) {
        console.log(
          line([`    ${s.stepKey}`, s.title], {
            role: s.role,
            deps: s.dependsOn.length > 0 ? s.dependsOn.join(',') : undefined,
            ticket: s.ticketId,
            phase: s.ticketPhase,
          }),
        )
      }
    }
    if (p.completionSummary) console.log(`  completion: ${p.completionSummary}`)
    return 0
  }

  if (sub === 'execute') {
    if (args.length !== 1) {
      throw new UsageError(
        'superagent plan execute <id|slug> [--mode <auto|backlog>] [--steps <k1,k2>] [--json]',
      )
    }
    const mode = o.mode?.trim()
    if (mode !== undefined && mode !== 'auto' && mode !== 'backlog') {
      throw new UsageError(`invalid --mode "${mode}" (expected auto or backlog)`)
    }
    const stepKeys = parseCsv(o.steps)
    const res = await api.call<PlanExecuteResponse>('plans/execute', {
      planId: normalizePlanRef(args[0]),
      ...(mode ? { mode } : {}),
      ...(stepKeys ? { stepKeys } : {}),
    })
    if (o.json) return print(res)
    console.log(
      line([`plan ${res.plan.id}`, res.plan.status, res.plan.slug], {
        created: res.createdTicketIds.length,
        started: res.startedTicketIds.length,
        backlog: res.backlogTicketIds.length,
      }),
    )
    if (res.startedTicketIds.length > 0) {
      console.log(`  started: ${res.startedTicketIds.join(', ')}`)
    }
    if (res.backlogTicketIds.length > 0) {
      console.log(`  backlog: ${res.backlogTicketIds.join(', ')}`)
    }
    return 0
  }

  if (sub === 'start-backlog') {
    if (args.length !== 1) {
      throw new UsageError('superagent plan start-backlog <id|slug> [--tickets <t1,t2>] [--json]')
    }
    const ticketIds = parseCsv(o.tickets)
    const res = await api.call<{ plan: PlanDetail; startedTicketIds: string[] }>(
      'plans/start-backlog',
      {
        planId: normalizePlanRef(args[0]),
        ...(ticketIds ? { ticketIds } : {}),
      },
    )
    if (o.json) return print(res)
    console.log(
      line([`plan ${res.plan.id}`, res.plan.status, res.plan.slug], {
        started: res.startedTicketIds.length > 0 ? res.startedTicketIds.join(',') : 'none',
      }),
    )
    return 0
  }

  if (sub === 'accept') {
    if (args.length !== 1) throw new UsageError('superagent plan accept <id|slug> [--json]')
    const res = await api.call<{ plan: PlanDetail }>('plans/accept', {
      planId: normalizePlanRef(args[0]),
    })
    if (o.json) return print(res)
    console.log(
      line([`plan ${res.plan.id}`, res.plan.status, res.plan.slug], { title: res.plan.title }),
    )
    return 0
  }

  if (sub === 'cancel') {
    if (args.length !== 1) {
      throw new UsageError(
        'superagent plan cancel <id|slug> [--reason "<why>"] [--stop-running] [--yes] [--json]',
      )
    }
    const planId = normalizePlanRef(args[0])
    const stopRunning = Boolean(o['stop-running'])
    const prompt = stopRunning
      ? `Cancel plan ${args[0]} and stop its running tickets?`
      : `Cancel plan ${args[0]}?`
    const confirmed = await confirmAction({
      yes: o.yes,
      json: o.json,
      prompt,
      nonInteractiveMessage: `Refusing to cancel plan ${args[0]}${stopRunning ? ' and stop running tickets' : ''} without confirmation; re-run with --yes to proceed.`,
      jsonData: {
        planId,
        ...(stopRunning ? { stopRunningTickets: true } : {}),
      },
    })
    if (!confirmed) return 1
    const res = await api.call<{ plan: PlanDetail }>('plans/cancel', {
      planId,
      ...(o.reason ? { reason: o.reason } : {}),
      ...(stopRunning ? { stopRunningTickets: true } : {}),
    })
    if (o.json) return print(res)
    console.log(
      line([`plan ${res.plan.id}`, res.plan.status, res.plan.slug], {
        reason: o.reason,
      }),
    )
    return 0
  }

  if (sub === 'activity') {
    if (args.length !== 1) {
      throw new UsageError(
        'superagent plan activity <id|slug> [--follow] [--after <cursor>] [--timeout <duration>] [--json]',
      )
    }
    const rawRef = args[0]
    const planRef = normalizePlanRef(rawRef)
    const initialAfter = parseNonNegativeInt(o.after, '--after')
    if (!o.follow) {
      const res = await api.call<{ items: PlanActivityEntry[] }>('plans/activity', {
        planId: planRef,
        after: initialAfter,
      })
      if (o.json) return print(res.items)
      if (res.items.length === 0) {
        if (process.stdout.isTTY) console.log(`No activity yet for plan ${rawRef}.`)
        return 0
      }
      for (const item of res.items) {
        printActivity(`plan:${item.planId}`, item)
      }
      return 0
    }

    const rawTimeout = o.timeout ?? '3600'
    const timeoutSec = parseTimeoutSeconds(rawTimeout)
    let cursor = initialAfter
    const resumeCmd = () =>
      `superagent plan activity ${rawRef} --follow${cursor > 0 ? ` --after ${cursor}` : ''}`
    return runWatchLoop({
      timeoutMs: timeoutSec * 1000,
      onInterrupt: () =>
        `\nDetached from plan ${rawRef} activity. Follow again with: ${resumeCmd()}`,
      onTimeout: () => `timed out after ${rawTimeout}; resume with: ${resumeCmd()}`,
      step: async (ctx) => {
        const res = await api.call<{ items: PlanActivityEntry[] }>(
          'plans/activity',
          { planId: planRef, after: cursor },
          { signal: ctx.signal },
        )
        for (const item of res.items) {
          if (o.json) console.log(JSON.stringify(item))
          else printActivity(`plan:${item.planId}`, item)
          if (item.id > cursor) cursor = item.id
        }
        return { done: false, delayMs: res.items.length > 0 ? 150 : 500 }
      },
    })
  }

  if (sub === 'archive') {
    if (args.length !== 1) throw new UsageError('superagent plan archive <id|slug> [--json]')
    const res = await api.call<{ plan: PlanDetail }>('plans/archive', {
      planId: normalizePlanRef(args[0]),
    })
    if (o.json) return print(res)
    console.log(
      line([`plan ${res.plan.id}`, res.plan.status, res.plan.slug], { title: res.plan.title }),
    )
    return 0
  }

  if (sub === 'unarchive') {
    if (args.length !== 1) throw new UsageError('superagent plan unarchive <id|slug> [--json]')
    const res = await api.call<{ plan: PlanDetail }>('plans/unarchive', {
      planId: normalizePlanRef(args[0]),
    })
    if (o.json) return print(res)
    console.log(
      line([`plan ${res.plan.id}`, res.plan.status, res.plan.slug], { title: res.plan.title }),
    )
    return 0
  }

  if (sub === 'delete') {
    if (args.length !== 1) {
      throw new UsageError('superagent plan delete <id|slug> [--yes] [--json]')
    }
    const rawRef = args[0]
    if (process.stdin.isTTY && !o.yes && !o.force) {
      const ok = await confirmPrompt(
        `Delete plan ${rawRef} permanently? This cannot be undone. [y/N] `,
      )
      if (!ok) {
        console.log('cancelled')
        return 1
      }
    }
    const res = await api.call<{ deleted: true; planId: number; slug: string }>('plans/delete', {
      planId: normalizePlanRef(rawRef),
    })
    if (o.json) return print(res)
    console.log(line([`plan ${res.planId}`, 'deleted', res.slug], {}))
    return 0
  }

  if (sub === 'export') {
    if (args.length !== 1) {
      throw new UsageError('superagent plan export <id|slug> [--write-to-project] [--json]')
    }
    const writeToProject = Boolean(o['write-to-project'])
    const res = await api.call<{ export: PlanExportResult }>('plans/export', {
      planId: normalizePlanRef(args[0]),
      ...(writeToProject ? { writeToProject: true } : {}),
    })
    if (o.json) return print(res.export)
    if (writeToProject) {
      console.log(res.export.writtenPath ?? res.export.suggestedFilename)
      return 0
    }
    process.stdout.write(
      res.export.markdown.endsWith('\n') ? res.export.markdown : `${res.export.markdown}\n`,
    )
    return 0
  }

  throw new UsageError(
    `unknown plan subcommand "${sub}" (expected list, show, activity, execute, start-backlog, accept, cancel, archive, unarchive, delete, or export)`,
  )
}

function parseAnswersJson(raw: string): QuestionAnswer[] {
  let parsed: unknown
  try {
    parsed = JSON.parse(raw)
  } catch (e) {
    throw new UsageError(`invalid --answers JSON: ${e instanceof Error ? e.message : String(e)}`)
  }
  if (!Array.isArray(parsed) || parsed.length === 0) {
    throw new UsageError('--answers must be a non-empty JSON array of answer objects')
  }
  const out: QuestionAnswer[] = []
  for (let i = 0; i < parsed.length; i++) {
    const item = parsed[i] as Record<string, unknown> | null
    if (
      !item ||
      typeof item !== 'object' ||
      typeof item.questionId !== 'string' ||
      !item.questionId.trim()
    ) {
      throw new UsageError(`--answers[${i}] must include a non-empty string "questionId"`)
    }
    const selectedKeys = Array.isArray(item.selectedKeys)
      ? item.selectedKeys.map((k) => String(k).trim()).filter(Boolean)
      : undefined
    const text = typeof item.text === 'string' && item.text.trim() ? item.text.trim() : undefined
    if ((!selectedKeys || selectedKeys.length === 0) && !text) {
      throw new UsageError(`--answers[${i}] must include "selectedKeys" or "text"`)
    }
    out.push({
      questionId: item.questionId.trim(),
      ...(selectedKeys && selectedKeys.length > 0 ? { selectedKeys } : {}),
      ...(text ? { text } : {}),
    })
  }
  return out
}

export function resolveInteractiveAnswer(item: QuestionItem, rawInput: string): QuestionAnswer {
  const trimmed = rawInput.trim()
  if (!trimmed) {
    throw new UsageError(`answer required for question "${item.id}"`)
  }
  const options = item.options ?? []
  if (options.length === 0) {
    return { questionId: item.id, text: trimmed }
  }
  const tokens = item.multiSelect
    ? trimmed
        .split(',')
        .map((s) => s.trim())
        .filter(Boolean)
    : [trimmed]

  const matchedKeys: string[] = []
  for (const tok of tokens) {
    const byKey = options.find((opt) => opt.key.toLowerCase() === tok.toLowerCase())
    if (byKey) {
      if (!matchedKeys.includes(byKey.key)) matchedKeys.push(byKey.key)
      continue
    }
    const idx = Number(tok)
    if (Number.isInteger(idx) && idx >= 1 && idx <= options.length) {
      const key = options[idx - 1].key
      if (!matchedKeys.includes(key)) matchedKeys.push(key)
      continue
    }
    // If any token doesn't match an option key/number, treat the whole response as free text.
    return { questionId: item.id, text: trimmed }
  }
  return { questionId: item.id, selectedKeys: matchedKeys }
}

export async function promptQuestionAnswers(
  card: QuestionCard,
  input: NodeJS.ReadableStream = process.stdin,
  output: NodeJS.WritableStream = process.stderr,
): Promise<QuestionAnswer[]> {
  const rl = createInterface({ input, output })
  const ac = new AbortController()
  let interrupted = false
  let closed = false
  const onInterrupt = () => {
    if (interrupted) return
    interrupted = true
    ac.abort()
  }
  const onClose = () => {
    closed = true
    if (!ac.signal.aborted) ac.abort()
  }
  rl.on('SIGINT', onInterrupt)
  rl.on('close', onClose)
  process.on('SIGINT', onInterrupt)
  process.on('SIGTERM', onInterrupt)
  try {
    if (card.title) output.write(`${card.title}\n`)
    if (card.context) output.write(`${card.context}\n`)
    const answers: QuestionAnswer[] = []
    for (const item of card.questions) {
      output.write(`\n[${item.id}] ${item.prompt}\n`)
      if (item.options?.length) {
        item.options.forEach((opt, i) => {
          const label = opt.label && opt.label !== opt.key ? opt.label : opt.key
          const desc = opt.description ? ` — ${opt.description}` : ''
          output.write(`  ${i + 1}) [${opt.key}] ${label}${desc}\n`)
        })
      }
      const promptHint = item.options?.length
        ? item.multiSelect
          ? 'Select option key(s)/number(s) comma-separated, or enter text: '
          : 'Select option key/number, or enter text: '
        : 'Answer: '
      while (true) {
        let raw: string
        try {
          raw = await rl.question(promptHint, { signal: ac.signal })
        } catch (err) {
          if (interrupted || closed || (err instanceof Error && err.name === 'AbortError')) {
            output.write('\n')
            throw new PromptInterruptedError(closed && !interrupted ? 'cancelled' : 'interrupted')
          }
          if ((err as NodeJS.ErrnoException)?.code === 'ERR_USE_AFTER_CLOSE') {
            output.write('\n')
            throw new PromptInterruptedError('cancelled')
          }
          throw err
        }
        if (!raw.trim()) {
          output.write('Please enter an answer (or press Ctrl+C to cancel).\n')
          continue
        }
        answers.push(resolveInteractiveAnswer(item, raw))
        break
      }
    }
    return answers
  } finally {
    rl.off('SIGINT', onInterrupt)
    rl.off('close', onClose)
    process.off('SIGINT', onInterrupt)
    process.off('SIGTERM', onInterrupt)
    rl.close()
  }
}

async function findPendingQuestionForAnswer(
  api: Client,
  questionId: string,
): Promise<QuestionCard> {
  const pending = await api.call<{ questions: QuestionCard[] }>('questions', {
    status: 'pending',
    limit: 200,
  })
  const card = pending.questions.find((q) => q.questionId === questionId)
  if (card) return card

  const recent = await api.call<{ questions: QuestionCard[] }>('questions', { limit: 200 })
  const existing = recent.questions.find((q) => q.questionId === questionId)
  if (existing) {
    throw new Error(`question ${questionId} is already ${existing.status}`)
  }
  throw new Error(`no such question ${questionId}`)
}

export async function question(api: Client, o: Opts, rest: string[]): Promise<number> {
  const [sub, ...args] = rest
  if (!sub || sub === 'list') {
    if (args.length > 0) {
      throw new UsageError(
        'superagent question list [--status <pending|answered|dismissed|declined>] [--ticket <id>] [--plan <id>] [--limit <n>] [--json]',
      )
    }
    const planId = parsePlanIdFlag(o.plan, '--plan')
    const limit = parsePositiveInt(o.limit, '--limit')
    const res = await api.call<{ questions: QuestionCard[] }>('questions', {
      ...(o.status ? { status: o.status } : {}),
      ...(o.ticket ? { ticketId: o.ticket } : {}),
      ...(planId !== undefined ? { planId } : {}),
      ...(limit !== undefined ? { limit } : {}),
    })
    if (o.json) return print(res.questions)
    if (res.questions.length === 0) {
      if (process.stdout.isTTY) console.log('No questions.')
      return 0
    }
    for (const q of res.questions) {
      console.log(
        line([q.questionId, q.status], {
          title: q.title,
          ticket: q.ticketId,
          plan: q.planId,
          role: q.role,
          at: q.createdAt ? formatTimestamp(q.createdAt) : undefined,
        }),
      )
      for (const item of q.questions) {
        console.log(`  [${item.id}] ${item.prompt}${item.multiSelect ? ' (multi-select)' : ''}`)
        for (const opt of item.options ?? []) {
          const label = opt.label && opt.label !== opt.key ? opt.label : opt.key
          console.log(`    - ${opt.key}: ${label}${opt.description ? ` — ${opt.description}` : ''}`)
        }
      }
    }
    return 0
  }

  if (sub === 'answer') {
    if (args.length !== 1) {
      throw new UsageError(
        'superagent question answer <id> [--option <k1,k2>] [--text <text>] [--item <subId>] [--answers <json>] [--json]',
      )
    }
    const questionId = args[0]
    const hasJsonAnswers = o.answers !== undefined
    const hasFlagAnswers = o.option !== undefined || o.text !== undefined

    if (hasJsonAnswers && (hasFlagAnswers || o.item !== undefined)) {
      throw new UsageError('pass either --answers <json> or --option/--text, not both')
    }

    let answers: QuestionAnswer[]
    if (hasJsonAnswers) {
      answers = parseAnswersJson(o.answers!)
    } else if (hasFlagAnswers) {
      const selectedKeys = parseCsv(o.option)
      const text = o.text?.trim() || undefined
      if (!selectedKeys && !text) {
        throw new UsageError('provide a non-empty --option <k1,k2> or --text <text>')
      }
      let itemId = o.item?.trim()
      if (!itemId) {
        const card = await findPendingQuestionForAnswer(api, questionId)
        if (card.questions.length === 1) {
          itemId = card.questions[0].id
        } else {
          const ids = card.questions.map((q) => q.id).join(', ')
          throw new UsageError(
            `question ${questionId} has ${card.questions.length} items (${ids}); pass --answers <json> or --item <id>`,
          )
        }
      }
      answers = [
        {
          questionId: itemId,
          ...(selectedKeys ? { selectedKeys } : {}),
          ...(text ? { text } : {}),
        },
      ]
    } else {
      if (!process.stdin.isTTY) {
        throw new UsageError(
          'stdin is not a TTY; pass --option <key>, --text <text>, or --answers <json> to answer non-interactively',
        )
      }
      const card = await findPendingQuestionForAnswer(api, questionId)
      try {
        answers = await promptQuestionAnswers(card)
      } catch (err) {
        if (err instanceof PromptInterruptedError) return err.exitCode
        throw err
      }
    }

    const res = await api.call<{ question: QuestionCard; rememberedMemory?: unknown }>(
      'questions/answer',
      { questionId, answers },
    )
    if (o.json) return print(res)
    console.log(
      line([res.question.questionId, res.question.status], {
        ticket: res.question.ticketId,
        plan: res.question.planId,
        by: res.question.answeredBy,
      }),
    )
    return 0
  }

  if (sub === 'dismiss') {
    if (args.length !== 1) throw new UsageError('superagent question dismiss <id> [--json]')
    const res = await api.call<{ question: QuestionCard }>('questions/dismiss', {
      questionId: args[0],
    })
    if (o.json) return print(res)
    console.log(
      line([res.question.questionId, res.question.status], {
        ticket: res.question.ticketId,
        plan: res.question.planId,
      }),
    )
    return 0
  }

  throw new UsageError(`unknown question subcommand "${sub}" (expected list, answer, or dismiss)`)
}

export async function proposal(api: Client, o: Opts, rest: string[]): Promise<number> {
  const [sub, ...args] = rest
  if (!sub || sub === 'list') {
    if (args.length > 0) {
      throw new UsageError(
        'superagent proposal list [--status <pending|applied|rejected|expired|stale>] [--limit <n>] [--json]',
      )
    }
    const limit = parsePositiveInt(o.limit, '--limit')
    const res = await api.call<{ proposals: ProposalCard[] }>('proposals', {
      ...(o.status ? { status: o.status } : {}),
      ...(limit !== undefined ? { limit } : {}),
    })
    if (o.json) return print(res.proposals)
    if (res.proposals.length === 0) {
      if (process.stdout.isTTY) console.log('No proposals.')
      return 0
    }
    for (const p of res.proposals) {
      console.log(
        line([p.proposalId, p.status, `${p.domain}.${p.action}`], {
          risk: p.riskLevel,
          ticket: p.sourceTicketId,
          summary: p.summary,
        }),
      )
    }
    return 0
  }

  if (sub === 'confirm') {
    if (args.length !== 1) throw new UsageError('superagent proposal confirm <id> [--json]')
    const res = await api.call<{
      proposal: ProposalCard
      result?: unknown
      receipt?: ProposalReceipt
    }>('proposals/confirm', { proposalId: args[0] })
    if (o.json) return print(res)
    console.log(
      line(
        [
          res.proposal.proposalId,
          res.proposal.status,
          `${res.proposal.domain}.${res.proposal.action}`,
        ],
        {
          target: res.receipt?.target,
          summary: res.receipt?.summary ?? res.proposal.summary,
        },
      ),
    )
    return 0
  }

  if (sub === 'cancel') {
    if (args.length !== 1) throw new UsageError('superagent proposal cancel <id> [--json]')
    const res = await api.call<{ proposal: ProposalCard }>('proposals/cancel', {
      proposalId: args[0],
    })
    if (o.json) return print(res)
    console.log(
      line(
        [
          res.proposal.proposalId,
          res.proposal.status,
          `${res.proposal.domain}.${res.proposal.action}`,
        ],
        {
          summary: res.proposal.summary,
        },
      ),
    )
    return 0
  }

  throw new UsageError(`unknown proposal subcommand "${sub}" (expected list, confirm, or cancel)`)
}
