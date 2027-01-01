// External issue intake commands: `superagent issue list` and `superagent issue start`.
import { randomUUID } from 'node:crypto'
import type { ExternalIssueListResult } from '../../../src/protocol/external-issues.ts'
import { type Client, UsageError } from '../client.ts'
import { line, print } from '../format.ts'
import type { Opts } from '../options.ts'
import {
  buildExternalIssuePrompt,
  resolveExternalIssueByRef,
  toExternalIssueRef,
} from './issue-ref.ts'
import { submit } from './tasks.ts'

export async function issue(api: Client, o: Opts, rest: string[]): Promise<number> {
  const [sub, ...args] = rest
  if (!sub || sub === 'list') return listIssues(api, o, args)
  if (sub === 'start') return startIssue(api, o, args)
  throw new UsageError(`unknown issue subcommand "${sub}" (expected list or start)`)
}

async function listIssues(api: Client, o: Opts, args: string[]): Promise<number> {
  if (args.length > 0) {
    throw new UsageError(
      'superagent issue list [--source all|github|linear] [--project <name>] [--search <text>] [--refresh] [--limit <n>]',
    )
  }
  const source = o.source?.trim().toLowerCase()
  if (source && source !== 'all' && source !== 'github' && source !== 'linear') {
    throw new UsageError(`invalid --source "${o.source}" (expected all, github, or linear)`)
  }
  let limit: number | undefined
  if (o.limit !== undefined) {
    const parsed = Number(o.limit)
    if (!Number.isInteger(parsed) || parsed <= 0) {
      throw new UsageError(`invalid --limit "${o.limit}" (expected positive integer)`)
    }
    limit = parsed
  }
  const res = await api.call<ExternalIssueListResult>('issues/list', {
    ...(source ? { source } : {}),
    ...(o.project ? { project: o.project } : {}),
    ...(o.search ? { query: o.search } : {}),
    ...(o.refresh ? { refresh: true } : {}),
    ...(limit !== undefined ? { limit } : {}),
  })
  if (o.json) return print(res)

  for (const status of res.providers ?? []) {
    if (status.notice) {
      console.error(`warning [${status.provider}]: ${status.notice}`)
    }
  }
  const items = res.issues ?? []
  if (items.length === 0) {
    console.log('No external issues found.')
    return 0
  }
  for (const item of items) {
    const linked = item.linkedTickets?.length
      ? item.linkedTickets.map((t) => t.ticketId).join(',')
      : undefined
    console.log(
      line([`[${item.provider}]`, item.identifier, item.title], {
        source: item.repo ?? item.teamKey,
        priority: item.priority,
        labels: item.labels.length > 0 ? item.labels.join(',') : undefined,
        linked,
      }),
    )
  }
  return 0
}

async function startIssue(api: Client, o: Opts, args: string[]): Promise<number> {
  if (args.length < 1) {
    throw new UsageError(
      'superagent issue start <issue-ref> [instructions...] [--scope <project>] [--role <name>] [--backlog] [--wait]',
    )
  }
  const [rawRef, ...extraWords] = args
  const projectHint = o.scope?.trim() || o.project?.trim() || undefined
  const detail = await resolveExternalIssueByRef(api, rawRef, { project: projectHint })
  const text = buildExternalIssuePrompt(detail, extraWords.join(' '))
  const scope = projectHint
  const role = o.role?.trim() || undefined
  const res = await api.call('ask', {
    text,
    requestId: randomUUID(),
    ...(scope ? { scope } : {}),
    ...(role ? { role } : {}),
    ...(o.backlog ? { startMode: 'backlog' } : {}),
    externalIssue: toExternalIssueRef(detail),
  })
  return submit(api, o, res)
}
