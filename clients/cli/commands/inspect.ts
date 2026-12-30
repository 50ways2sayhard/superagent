// Looking at what happened: tickets, status, projects, roles, why, trace, run, usage, metrics, feedback, replay (§17.4–17.6).
import { existsSync, readFileSync, statSync } from 'node:fs'
import { basename, join, resolve } from 'node:path'
import { parse } from 'yaml'
import { expandHome } from '../../../src/config/path.ts'
import { parseRules } from '../../../src/protocol/rules.ts'
import { type Client, UsageError } from '../client.ts'
import { confirmAction } from '../confirm.ts'
import { duration, elapsed, formatCost, line, notFound, print } from '../format.ts'
import type { Opts } from '../options.ts'

export async function tickets(api: Client, o: Opts, rest: string[] = []): Promise<number> {
  if (rest.length > 0) {
    throw new UsageError(
      'superagent ticket list [--active] [--all] [--project <name>] [--phase <phase>] [--search <text>] [--limit <n>] [--json]',
    )
  }
  let limit: number | undefined
  if (o.limit !== undefined) {
    const parsed = Number(o.limit)
    if (!Number.isInteger(parsed) || parsed <= 0) {
      throw new UsageError(`invalid --limit "${o.limit}" (expected positive integer)`)
    }
    limit = parsed
  }
  const phases = o.phase
    ? new Set(
        o.phase
          .split(',')
          .map((p) => p.trim())
          .filter(Boolean),
      )
    : undefined
  const includeArchived = Boolean(o.all || phases?.has('archived'))
  const payload: Record<string, unknown> = {
    ...(includeArchived ? { includeArchived: true } : {}),
    ...(o.phase ? { phase: o.phase } : {}),
    ...(o.project ? { project: o.project } : {}),
    ...(o.search ? { search: o.search } : {}),
    ...(!o.active && limit !== undefined ? { limit } : {}),
  }
  const { tickets: rawTickets } =
    Object.keys(payload).length > 0 ? await api.call('tickets', payload) : await api.call('tickets')
  let filtered = rawTickets as {
    id: string
    phase: string
    project?: string
    projectId?: string
    scope?: string
    follows: { url: string }[]
    ended?: { reason?: string } | null
    archived?: { reason?: string } | null
    title?: string
    worker?: { profile: string; kind?: string }
  }[]
  if (o.active) {
    filtered = filtered.filter(
      (t) => t.phase !== 'ended' && t.phase !== 'archived' && !t.ended && !t.archived,
    )
    if (limit !== undefined) {
      filtered = filtered.slice(0, limit)
    }
  }
  if (o.json) return print(filtered)
  if (filtered.length === 0) {
    if (process.stdout.isTTY) console.log('No tickets.')
    return 0
  }
  for (const t of filtered) {
    console.log(
      line([t.id, t.phase], {
        project: t.project ?? t.scope,
        follows: t.follows.map((f: { url: string }) => f.url).join(',') || undefined,
        ended: t.ended?.reason,
        archived: t.archived ? (t.archived.reason ?? 'yes') : undefined,
        title: t.title && t.title !== t.id ? t.title : undefined,
        worker: t.worker
          ? t.worker.kind === 'review'
            ? `${t.worker.profile} (review)`
            : t.worker.profile
          : undefined,
      }),
    )
  }
  return 0
}

export async function deliverables(api: Client, o: Opts, rest: string[] = []): Promise<number> {
  if (rest.length > 1) {
    throw new UsageError(
      'superagent deliverables [ticket] [--project <name>] [--role <name>] [--kind <kind>] [--query <text>] [--limit <n>] [--json]',
    )
  }
  let limit: number | undefined
  if (o.limit !== undefined) {
    const parsed = Number(o.limit)
    if (!Number.isInteger(parsed) || parsed <= 0) {
      throw new UsageError(`invalid --limit "${o.limit}" (expected positive integer)`)
    }
    limit = parsed
  }
  const ticketId = rest[0]?.trim() || undefined
  const rawKinds = parseCsvFlag(o.kind)
  const kind = rawKinds && rawKinds.length > 1 ? rawKinds : rawKinds?.[0]
  const payload: Record<string, unknown> = {
    ...(ticketId ? { ticketId } : {}),
    ...(o.project ? { project: o.project } : {}),
    ...(o.role ? { role: o.role } : {}),
    ...(kind ? { kind } : {}),
    ...(o.query ? { query: o.query } : {}),
    ...(limit !== undefined ? { limit } : {}),
  }
  const res = await api.call<{
    deliverables: {
      ticketId: string
      status: string
      kind?: string
      title?: string
      project?: string
      role?: string
      pr?: string
      filePath?: string
      files?: string[]
      links?: string[]
    }[]
  }>('deliverables', payload)
  const items = res.deliverables ?? []
  if (o.json) return print(items)
  if (items.length === 0) {
    if (process.stdout.isTTY) console.log('No deliverables.')
    return 0
  }
  for (const d of items) {
    console.log(
      line([d.ticketId, d.kind ?? d.status], {
        title: d.title,
        project: d.project,
        role: d.role,
        pr: d.pr,
        file: d.filePath,
        files: !d.filePath && d.files?.length ? d.files.join(',') : undefined,
        links: d.links?.length ? d.links.join(',') : undefined,
      }),
    )
  }
  return 0
}

function isGitUrl(value: string): boolean {
  return /^(https?:\/\/|ssh:\/\/|git@)/i.test(value) || /\.git$/i.test(value)
}

function sanitizeProjectName(raw: string): string {
  return (
    raw
      .replace(/\.git$/i, '')
      .replace(/[\s@]+/g, '-')
      .replace(/^-+|-+$/g, '') || 'project'
  )
}

function deriveGitProjectName(url: string): string {
  const cleaned = url.replace(/\/+$/, '')
  const lastSegment = cleaned.split(/[/:]/).filter(Boolean).pop() ?? 'project'
  return sanitizeProjectName(lastSegment)
}

function parseCsvFlag(raw: string | undefined): string[] | undefined {
  if (raw === undefined) return undefined
  return raw
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean)
}

export async function projects(api: Client, o: Opts, rest: string[] = []): Promise<number> {
  const [sub, ...args] = rest
  if (!sub || sub === 'list') {
    if (args.length > 0) throw new UsageError('superagent projects [list] [--json]')
    const res = await api.call('projects')
    const list = (res.projects ?? []) as {
      name: string
      kind: string
      path?: string
      gitUrl?: string
      ownerRole?: string
    }[]
    if (o.json) return print(list)
    if (list.length === 0) {
      console.log('No projects configured.')
      return 0
    }
    for (const p of list) {
      console.log(line([p.name, p.kind], { location: p.path ?? p.gitUrl, owner: p.ownerRole }))
    }
    return 0
  }

  if (sub === 'add') {
    if (args.length > 1) {
      throw new UsageError(
        'superagent projects add [<path|git-url>] [--name <name>] [--kind <local|git>] [--git-url <url>] [--branch <branch>] [--owner-role <role>] [--description <text>] [--json]',
      )
    }
    const rawTarget = args[0]?.trim()
    const explicitGitUrl = o['git-url']?.trim()
    if (rawTarget && explicitGitUrl) {
      throw new UsageError('pass either <path|git-url> or --git-url <url>, not both')
    }
    const explicitKind = o.kind?.trim()
    if (explicitKind && explicitKind !== 'local' && explicitKind !== 'git') {
      throw new UsageError(`invalid --kind "${explicitKind}" (expected local or git)`)
    }
    const branch = o.branch?.trim()
    if (branch?.startsWith('-')) {
      throw new UsageError(`invalid --branch "${branch}" (must not start with '-')`)
    }
    const kind: 'local' | 'git' =
      (explicitKind as 'local' | 'git' | undefined) ??
      (explicitGitUrl || (rawTarget && isGitUrl(rawTarget)) ? 'git' : 'local')

    let projectPath: string | undefined
    let gitUrl: string | undefined
    if (kind === 'local') {
      if (explicitGitUrl) {
        throw new UsageError('--git-url cannot be used with --kind local')
      }
      if (!rawTarget) {
        throw new UsageError(
          'projects add requires a local <path> (or --git-url <url> for a git project)',
        )
      }
      projectPath = resolve(expandHome(rawTarget))
    } else {
      gitUrl = explicitGitUrl || rawTarget
      if (!gitUrl) {
        throw new UsageError('projects add --kind git requires <git-url> or --git-url <url>')
      }
      if (gitUrl.startsWith('-')) {
        throw new UsageError(`invalid git URL "${gitUrl}" (must not start with '-')`)
      }
    }

    const name =
      o.name?.trim() ||
      (kind === 'local'
        ? sanitizeProjectName(basename(projectPath!))
        : deriveGitProjectName(gitUrl!))
    if (/[\s@]/.test(name)) {
      throw new UsageError(`invalid project name "${name}" (must not contain whitespace or @)`)
    }

    const res = await api.call<{
      projects: {
        id?: string
        name: string
        kind: string
        path?: string
        gitUrl?: string
        branch?: string
        ownerRole?: string
        description?: string
      }[]
      warnings?: string[]
    }>('projects/save', {
      project: {
        name,
        kind,
        ...(projectPath ? { path: projectPath } : {}),
        ...(gitUrl ? { gitUrl } : {}),
        ...(branch ? { branch } : {}),
        ...(o['owner-role']?.trim() ? { ownerRole: o['owner-role'].trim() } : {}),
        ...(o.description?.trim() ? { description: o.description.trim() } : {}),
      },
    })
    const saved = res.projects.find((p) => p.name === name)
    if (o.json) {
      return print({
        ok: true,
        project: saved ?? null,
        projects: res.projects,
        ...(res.warnings?.length ? { warnings: res.warnings } : {}),
      })
    }
    console.log(
      line(['saved project', name, kind], {
        location: saved?.path ?? saved?.gitUrl ?? projectPath ?? gitUrl,
        branch: saved?.branch,
        owner: saved?.ownerRole,
      }),
    )
    for (const w of res.warnings ?? []) {
      console.error(`warning: ${w}`)
    }
    return 0
  }

  if (sub === 'remove') {
    const target = args[0]?.trim()
    if (!target || args.length > 1) {
      throw new UsageError('superagent projects remove <name|id> [--yes] [--json]')
    }
    const confirmed = await confirmAction({
      yes: o.yes,
      json: o.json,
      prompt: `Remove project "${target}"?`,
      nonInteractiveMessage: `Refusing to remove project "${target}" without confirmation; re-run with --yes to proceed.`,
      jsonData: { project: target },
    })
    if (!confirmed) return 1
    const res = await api.call<{ projects: unknown[] }>('projects/save', { delete: target })
    if (o.json) {
      return print({ ok: true, removed: target, projects: res.projects })
    }
    console.log(`removed project ${target}`)
    return 0
  }

  throw new UsageError(`unknown projects subcommand "${sub}" (expected list, add, or remove)`)
}

export async function roles(api: Client, o: Opts, rest: string[] = []): Promise<number> {
  const [sub, ...args] = rest
  if (!sub || sub === 'list') {
    if (args.length > 0) throw new UsageError('superagent roles [list] [--json]')
    const res = await api.call('roles')
    const list = (res.roles ?? []) as {
      name: string
      collaboration: string
      workers: string[]
      model?: { provider?: { name?: string }; modelId?: string }
    }[]
    if (o.json) return print(res)
    if (list.length === 0) {
      console.log('No roles configured.')
      return 0
    }
    for (const r of list) {
      const model =
        r.model?.provider?.name && r.model?.modelId
          ? `${r.model.provider.name}/${r.model.modelId}`
          : undefined
      console.log(line([r.name, r.collaboration], { model, workers: r.workers.join(',') }))
    }
    return 0
  }

  if (sub === 'add') {
    const name = args[0]?.trim()
    if (!name || args.length > 1) {
      throw new UsageError(
        'superagent roles add <name> (--prompt <text> | --prompt-file <path>) [--model <provider/model>] [--workers <id1,id2>] [--collaboration <solo|delegate|review>] [--thinking-level <level>] [--skills <s1,s2>] [--json]',
      )
    }
    if (o.prompt !== undefined && o['prompt-file'] !== undefined) {
      throw new UsageError('pass either --prompt or --prompt-file, not both')
    }
    let prompt = o.prompt
    if (o['prompt-file'] !== undefined) {
      const filePath = resolve(expandHome(o['prompt-file']))
      if (!existsSync(filePath)) {
        throw new UsageError(`prompt file not found: ${filePath}`)
      }
      if (statSync(filePath).isDirectory()) {
        throw new UsageError(`prompt file is a directory: ${filePath}`)
      }
      prompt = readFileSync(filePath, 'utf8')
    }
    if (!prompt?.trim()) {
      throw new UsageError('roles add requires --prompt <text> or --prompt-file <path>')
    }

    const model = o.model?.trim()
    if (model !== undefined) {
      const slash = model.indexOf('/')
      if (slash <= 0 || slash === model.length - 1) {
        throw new UsageError(
          `invalid --model "${model}" (expected <provider>/<modelId>, e.g. anthropic/claude-sonnet-4-5)`,
        )
      }
    }

    const collaboration = o.collaboration?.trim()
    if (
      collaboration !== undefined &&
      collaboration !== 'solo' &&
      collaboration !== 'delegate' &&
      collaboration !== 'review'
    ) {
      throw new UsageError(
        `invalid --collaboration "${collaboration}" (expected solo, delegate, or review)`,
      )
    }

    const workers = parseCsvFlag(o.workers)
    const skills = parseCsvFlag(o.skills)
    const thinkingLevel = o['thinking-level']?.trim()

    const res = await api.call<{
      roles: {
        id?: string
        name: string
        collaboration: string
        workers: string[]
        model?: { provider?: { name?: string }; modelId?: string }
      }[]
    }>('roles/save', {
      role: {
        name,
        prompt,
        ...(model ? { model } : {}),
        ...(workers !== undefined ? { workers } : {}),
        ...(collaboration ? { collaboration } : {}),
        ...(thinkingLevel ? { thinkingLevel } : {}),
        ...(skills !== undefined ? { skills } : {}),
      },
    })
    const saved = res.roles.find((r) => r.name === name)
    if (o.json) {
      return print({ ok: true, role: saved ?? null, roles: res.roles })
    }
    const savedModel =
      saved?.model?.provider?.name && saved?.model?.modelId
        ? `${saved.model.provider.name}/${saved.model.modelId}`
        : model
    console.log(
      line(['saved role', name, saved?.collaboration ?? collaboration ?? 'solo'], {
        model: savedModel,
        workers: saved?.workers.join(',') || undefined,
      }),
    )
    return 0
  }

  if (sub === 'remove') {
    const target = args[0]?.trim()
    if (!target || args.length > 1) {
      throw new UsageError('superagent roles remove <name> [--force] [--yes] [--json]')
    }
    const confirmed = await confirmAction({
      yes: o.yes,
      json: o.json,
      prompt: o.force
        ? `Force-remove role "${target}" (even if referenced by active tickets)?`
        : `Remove role "${target}"?`,
      nonInteractiveMessage: `Refusing to remove role "${target}" without confirmation; re-run with --yes to proceed.`,
      jsonData: { role: target, ...(o.force ? { force: true } : {}) },
    })
    if (!confirmed) return 1
    const res = await api.call<{ roles: unknown[]; clearedProjectOwners?: string[] }>(
      'roles/save',
      {
        delete: target,
        ...(o.force ? { force: true } : {}),
      },
    )
    if (o.json) {
      return print({
        ok: true,
        removed: target,
        roles: res.roles,
        ...(res.clearedProjectOwners?.length
          ? { clearedProjectOwners: res.clearedProjectOwners }
          : {}),
      })
    }
    console.log(`removed role ${target}`)
    if (res.clearedProjectOwners?.length) {
      console.log(`cleared owner role on project(s): ${res.clearedProjectOwners.join(', ')}`)
    }
    return 0
  }

  throw new UsageError(`unknown roles subcommand "${sub}" (expected list, add, or remove)`)
}

export async function status(api: Client, o: Opts): Promise<number> {
  const s = await api.call('status')
  if (o.json) print(s)
  else {
    console.log(s.code === 0 ? 'status: ok (0)' : `status: component errors (${s.code})`)
    for (const { kind, silentMs, ...rest } of s.items) {
      console.log(line(['  ' + kind], { ...rest, silent: silentMs && duration(silentMs) }))
    }
  }
  return s.code
}

export async function why(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length !== 1) throw new UsageError('superagent why <trigger | ticket | link>')
  const a = rest[0]
  const w = await api.call('why', { ref: a })
  if (w.outcome === 'unknown') return notFound(a, o.json)
  if (o.json) return print(w)
  console.log(
    line([w.triggerId ?? a, w.outcome], {
      reason: w.reason,
      detail: w.detail,
      note: w.note,
      ticket: w.ticketId,
      tickets: w.ticketIds?.join(','),
    }),
  )
  return 0
}

export async function trace(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length !== 1) throw new UsageError('superagent trace <ticket | trigger | link>')
  const a = rest[0]
  const t = await api.call('trace', { ref: a })
  if (t.entries.length === 0) return notFound(a, o.json)
  if (o.json) return print(t)
  console.log(t.ticketId ?? t.triggerId ?? a)
  const start = t.entries[0].at
  for (const e of t.entries)
    console.log(`  ${elapsed(e.at - start).padEnd(9)} ${e.kind.padEnd(22)} ${describe(e, start)}`)
  return 0
}

export async function runInfo(api: Client, o: Opts, rest: string[]): Promise<number> {
  if (rest.length !== 1) throw new UsageError('superagent run <assignment>')
  const a = rest[0]
  const ended = await api.call('run', { assignmentId: a })
  if (o.json) return print(ended.data)
  const { archive, durationMs, firstEventMs, ...restData } = ended.data
  console.log(
    line([a], {
      ticket: ended.ticketId,
      ...restData,
      duration: duration(durationMs),
      firstEvent: firstEventMs !== undefined ? duration(firstEventMs) : undefined,
    }),
  )
  console.log(line(['  '], { archive }))
  // Prefer Hub-returned archive files so remote CLI callers work identically; fall back to local disk.
  const files: string[] = Array.isArray(ended.files)
    ? ended.files
    : ['invocation.json', 'stream.jsonl', 'stderr.log', 'context.json', 'summary.json'].filter(
        (f) => existsSync(join(archive, f)),
      )
  for (const f of files) console.log(`    ${f}`)
  return 0
}

export async function usage(api: Client, o: Opts, rest: string[]): Promise<number> {
  const a = rest[0]
  const u = await api.call('usage', a ? { ticketId: a } : {})
  if (o.json) return print(u)
  console.log(
    line(['total'], {
      runs: u.runs,
      duration: duration(u.durationMs),
      in: u.inputTokens,
      out: u.outputTokens,
      costUsd: formatCost(u.costUsd),
    }),
  )
  for (const t of u.tickets) {
    console.log(
      line(['  ' + t.ticketId], {
        title: t.title,
        runs: t.runs,
        duration: duration(t.durationMs),
        in: t.inputTokens,
        out: t.outputTokens,
        costUsd: formatCost(t.costUsd),
      }),
    )
  }
  return 0
}

export async function metrics(api: Client, o: Opts): Promise<number> {
  const m = await api.call('metrics')
  if (o.json) return print(m)
  console.log(line(['dispositions'], m.dispositions))
  console.log(line(['tickets'], m.tickets))
  console.log(
    line(['assignments'], { ...m.assignments, duration: duration(m.assignments.durationMs) }),
  )
  console.log(line(['outbox'], m.outbox))
  console.log(line(['usage'], { ...m.usage, costUsd: formatCost(m.usage.costUsd) }))
  if (m.attention) {
    console.log(
      line(['attention'], {
        interventions: m.attention.humanInterventions,
        perTicket: m.attention.interventionsPerTicket ?? undefined,
        delivered: m.attention.deliveredMessages,
        readTokensEst: m.attention.humanReadTokensEst,
        firstPassReview:
          m.attention.firstPassReviewRate !== null
            ? `${Math.round(m.attention.firstPassReviewRate * 100)}%`
            : undefined,
      }),
    )
  }
  return 0
}

export async function feedback(api: Client, o: Opts, rest: string[]): Promise<number> {
  const [a, b] = rest
  if (!a || !b || rest.length > 2)
    throw new UsageError(
      'superagent feedback <ticket | trigger | link> <correct|false_wake|missed_wake|bad_output> [--reason "<why>"]',
    )
  const r = await api.call('feedback', { ref: a, label: b, note: o.reason })
  if (o.json) return print(r)
  console.log(line([r.triggerId, b], { ticket: r.ticketId }))
  return 0
}

export async function decide(api: Client, o: Opts, rest: string[]): Promise<number> {
  const [topic, ...words] = rest
  const quote = words.join(' ').trim()
  if (!topic || !quote)
    throw new UsageError(
      'superagent decide <topic> <quote...> [--kind decided|wont_do] [--scope <scope>] [--ticket <id>]',
    )
  const { entry } = await api.call('decision-log/add', {
    topic,
    quote,
    ...(o.kind ? { kind: o.kind } : {}),
    ...(o.scope ? { scope: o.scope } : {}),
    ...(o.ticket ? { ticketId: o.ticket } : {}),
  })
  if (o.json) return print(entry)
  console.log(
    line([`D-${entry.id}`, entry.kind, entry.topic], {
      by: entry.by,
      scope: entry.scope,
      ticket: entry.ticketId,
      quote: entry.quote,
    }),
  )
  return 0
}

export async function decisions(api: Client, o: Opts, rest: string[]): Promise<number> {
  const a = rest[0]
  const { entries } = await api.call('decision-log', {
    ...(o.scope ? { scope: o.scope } : {}),
    ...((o.topic ?? a) ? { topic: o.topic ?? a } : {}),
  })
  if (o.json) return print(entries)
  if (entries.length === 0) {
    if (process.stdout.isTTY) console.log('No decisions recorded.')
    return 0
  }
  for (const e of entries) {
    console.log(
      line([`D-${e.id}`, e.kind, e.topic], {
        by: e.by,
        scope: e.scope,
        ticket: e.ticketId,
        date: new Date(e.at).toISOString().slice(0, 10),
        quote: e.quote,
      }),
    )
  }
  return 0
}

export async function replay(api: Client, o: Opts): Promise<number> {
  const rules = o.policy
    ? parseRules(parse(readFileSync(o.policy, 'utf8')), o.policy, 'admin')
    : undefined
  const r = await api.call('replay', rules ? { rules } : {})
  if (o.json) {
    print(r)
    return r.regressions > 0 ? 1 : 0
  }
  console.log(line(['replay'], { total: r.total, changed: r.changed, regressions: r.regressions }))
  for (const i of r.items) {
    if (!i.changed && !i.verdict && i.labels.length === 0) continue
    const bDesc = i.before.note ? `${i.before.decision}(${i.before.note})` : i.before.decision
    const aDesc = i.after.note ? `${i.after.decision}(${i.after.note})` : i.after.decision
    console.log(
      line([`  ${i.triggerId}`, `${bDesc} -> ${aDesc}`], {
        rules: i.after.rules.join(',') || undefined,
        labels: i.labels.join(',') || undefined,
        verdict: i.verdict,
      }),
    )
  }
  return r.regressions > 0 ? 1 : 0
}

function describe(
  e: {
    kind: string
    data: Record<string, unknown>
    triggerId?: string
    assignmentId?: string
    ref?: string
  },
  start: number,
): string {
  const { at, ...data } = e.data
  return line([], {
    ...data,
    // Scheduled times read relative to the start of the trace, like the left column.
    ...(typeof at === 'number' ? { at: elapsed(at - start) } : {}),
    ...(e.kind.startsWith('trigger.') ? { trigger: e.triggerId } : {}),
    assignment: e.assignmentId,
    ref: e.ref,
  })
}
