// Cross-platform desktop handoff: `superagent open <target>` and `--desktop` flags.
import { spawn } from 'node:child_process'
import { UsageError } from '../client.ts'
import { print } from '../format.ts'
import type { Opts } from '../options.ts'

export const MAX_DEEP_LINK_PROMPT_LENGTH = 8000

function hasControlChars(value: string, allowNewlines: boolean): boolean {
  for (let i = 0; i < value.length; i += 1) {
    const code = value.charCodeAt(i)
    if (code === 0x7f) return true
    if (code < 0x20) {
      if (allowNewlines && (code === 0x09 || code === 0x0a || code === 0x0d)) {
        continue
      }
      return true
    }
  }
  return false
}

const ALLOWED_DEEP_LINK_HOSTS = new Set(['ticket', 'plan', 'question', 'thread', 'settings', 'new'])

export interface DesktopLaunchSpec {
  command: string
  args: string[]
}

export type DesktopCommandRunner = (spec: DesktopLaunchSpec) => Promise<void>

export interface NewTaskDeepLinkOptions {
  project?: string
  branch?: string
  prompt?: string
  issue?: string
  source?: string
}

function assertCleanSingleLine(value: string, label: string): string {
  const trimmed = value.trim()
  if (!trimmed) {
    throw new UsageError(`${label} cannot be empty`)
  }
  if (hasControlChars(trimmed, false)) {
    throw new UsageError(`${label} contains unsupported control characters`)
  }
  return trimmed
}

function assertCleanPrompt(value: string): string {
  if (hasControlChars(value, true)) {
    throw new UsageError('prompt contains unsupported control characters')
  }
  if (value.length > MAX_DEEP_LINK_PROMPT_LENGTH) {
    throw new UsageError(
      `prompt exceeds maximum deep-link length of ${MAX_DEEP_LINK_PROMPT_LENGTH} characters`,
    )
  }
  return value
}

export function buildTicketDeepLinkUri(ticketId: string): string {
  const clean = assertCleanSingleLine(ticketId, 'ticket ID')
  return `superagent://ticket/${encodeURIComponent(clean)}`
}

export function buildPlanDeepLinkUri(planRef: string): string {
  const clean = assertCleanSingleLine(planRef, 'plan ID or slug')
  return `superagent://plan/${encodeURIComponent(clean)}`
}

export function buildQuestionDeepLinkUri(questionId: string): string {
  const clean = assertCleanSingleLine(questionId, 'question ID')
  return `superagent://question/${encodeURIComponent(clean)}`
}

export function buildThreadDeepLinkUri(threadId: string): string {
  const clean = assertCleanSingleLine(threadId, 'thread ID')
  return `superagent://thread/${encodeURIComponent(clean)}`
}

export function buildSettingsDeepLinkUri(section?: string): string {
  const trimmed = section?.trim()
  if (!trimmed) return 'superagent://settings'
  const clean = assertCleanSingleLine(trimmed, 'settings section')
  return `superagent://settings/${encodeURIComponent(clean)}`
}

export function buildNewTaskDeepLinkUri(options: NewTaskDeepLinkOptions): string {
  const pairs: [string, string][] = []
  if (options.project?.trim()) {
    pairs.push(['project', assertCleanSingleLine(options.project, 'project')])
  }
  if (options.branch?.trim()) {
    pairs.push(['branch', assertCleanSingleLine(options.branch, 'branch')])
  }
  if (options.prompt !== undefined && options.prompt.length > 0) {
    pairs.push(['prompt', assertCleanPrompt(options.prompt)])
  }
  if (options.issue?.trim()) {
    pairs.push(['issue', assertCleanSingleLine(options.issue, 'issue')])
  }
  if (options.source?.trim()) {
    pairs.push(['source', assertCleanSingleLine(options.source, 'source')])
  }
  if (pairs.length === 0) return 'superagent://new'
  const query = pairs.map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`).join('&')
  return `superagent://new?${query}`
}

export function validateDeepLinkUri(raw: string): string {
  const trimmed = raw.trim()
  if (!trimmed) {
    throw new UsageError('deep link URI cannot be empty')
  }
  if (hasControlChars(trimmed, false)) {
    throw new UsageError('deep link URI contains unsupported control characters')
  }
  let parsed: URL
  try {
    parsed = new URL(trimmed)
  } catch {
    throw new UsageError(`invalid deep link URI: ${trimmed}`)
  }
  if (parsed.protocol !== 'superagent:') {
    throw new UsageError(`unsupported URI scheme "${parsed.protocol}" (expected superagent://)`)
  }
  const host = parsed.hostname.toLowerCase()
  if (!ALLOWED_DEEP_LINK_HOSTS.has(host)) {
    throw new UsageError(
      `unsupported deep link target "${host || '(empty)'}" (expected ticket, plan, question, thread, settings, or new)`,
    )
  }
  const prompt = parsed.searchParams.get('prompt')
  if (prompt !== null) {
    assertCleanPrompt(prompt)
  }
  return trimmed
}

export function resolveDesktopLaunchSpec(
  uri: string,
  platform: NodeJS.Platform = process.platform,
  env: NodeJS.ProcessEnv = process.env,
): DesktopLaunchSpec {
  const override = env.SA_DESKTOP_OPEN_CMD?.trim()
  if (override) {
    return { command: override, args: [uri] }
  }
  if (platform === 'darwin') {
    return { command: 'open', args: [uri] }
  }
  if (platform === 'win32') {
    return { command: 'cmd', args: ['/c', 'start', '', uri] }
  }
  return { command: 'xdg-open', args: [uri] }
}

async function defaultDesktopRunner(spec: DesktopLaunchSpec): Promise<void> {
  await new Promise<void>((resolve, reject) => {
    const child = spawn(spec.command, spec.args, {
      stdio: ['ignore', 'ignore', 'pipe'],
    })
    let stderr = ''
    child.stderr?.on('data', (chunk: Buffer | string) => {
      stderr += typeof chunk === 'string' ? chunk : chunk.toString('utf8')
    })
    child.on('error', (err: NodeJS.ErrnoException) => {
      if (err.code === 'ENOENT') {
        reject(new Error(`could not launch desktop app: "${spec.command}" was not found on PATH`))
        return
      }
      reject(new Error(`failed to launch desktop app: ${err.message}`))
    })
    child.on('close', (code) => {
      if (code === 0) {
        resolve()
      } else {
        const detail = stderr.trim()
        reject(
          new Error(
            detail
              ? `desktop launcher exited with code ${code}: ${detail}`
              : `desktop launcher exited with code ${code}`,
          ),
        )
      }
    })
  })
}

export async function openDeepLinkInDesktop(
  uri: string,
  opts: {
    json?: boolean
    platform?: NodeJS.Platform
    env?: NodeJS.ProcessEnv
    runner?: DesktopCommandRunner
  } = {},
): Promise<number> {
  const validated = validateDeepLinkUri(uri)
  const spec = resolveDesktopLaunchSpec(validated, opts.platform, opts.env)
  const runner = opts.runner ?? defaultDesktopRunner
  await runner(spec)
  if (opts.json) {
    return print({ ok: true, uri: validated, launched: true })
  }
  console.log(`opened ${validated}`)
  return 0
}

export function resolveOpenTargetUri(o: Opts, rest: string[]): string {
  if (rest.length === 0) {
    throw new UsageError(
      'superagent open <superagent://...|ticket <id>|plan <id|slug>|question <id>|thread <id>|settings [section]|new [prompt...]>',
    )
  }

  const first = rest[0]!.trim()
  if (first.toLowerCase().startsWith('superagent://')) {
    if (rest.length > 1) {
      throw new UsageError('superagent open <superagent://...> accepts a single URI argument')
    }
    return validateDeepLinkUri(first)
  }

  const slashIdx = first.indexOf('/')
  const kind = (slashIdx === -1 ? first : first.slice(0, slashIdx)).toLowerCase()
  const inlineArg = slashIdx === -1 ? undefined : first.slice(slashIdx + 1)
  const tail = inlineArg !== undefined ? [inlineArg, ...rest.slice(1)] : rest.slice(1)

  switch (kind) {
    case 'ticket': {
      if (tail.length !== 1 || !tail[0]?.trim()) {
        throw new UsageError('superagent open ticket <id>')
      }
      return buildTicketDeepLinkUri(tail[0])
    }
    case 'plan': {
      if (tail.length !== 1 || !tail[0]?.trim()) {
        throw new UsageError('superagent open plan <id|slug>')
      }
      return buildPlanDeepLinkUri(tail[0])
    }
    case 'question': {
      if (tail.length !== 1 || !tail[0]?.trim()) {
        throw new UsageError('superagent open question <id>')
      }
      return buildQuestionDeepLinkUri(tail[0])
    }
    case 'thread': {
      if (tail.length !== 1 || !tail[0]?.trim()) {
        throw new UsageError('superagent open thread <id>')
      }
      return buildThreadDeepLinkUri(tail[0])
    }
    case 'settings': {
      if (tail.length > 1) {
        throw new UsageError('superagent open settings [section]')
      }
      return buildSettingsDeepLinkUri(tail[0])
    }
    case 'new': {
      const prompt = (o.prompt ?? tail.join(' ')).trim()
      return buildNewTaskDeepLinkUri({
        project: o.project ?? o.scope,
        branch: o.branch,
        prompt: prompt || undefined,
        issue: o.issue,
        source: 'cli',
      })
    }
    default:
      throw new UsageError(
        `unknown open target "${first}" (expected superagent://..., ticket, plan, question, thread, settings, or new)`,
      )
  }
}

export async function openInDesktop(
  o: Opts,
  rest: string[],
  runner?: DesktopCommandRunner,
): Promise<number> {
  const uri = resolveOpenTargetUri(o, rest)
  return openDeepLinkInDesktop(uri, { json: o.json, runner })
}

export async function askDesktopHandoff(
  o: Opts,
  rest: string[],
  runner?: DesktopCommandRunner,
): Promise<number> {
  if (o.wait) {
    throw new UsageError('--desktop cannot be combined with --wait')
  }
  const prompt = rest.join(' ').trim()
  if (!prompt && !o.issue?.trim()) {
    throw new UsageError('superagent ask <task...> --desktop')
  }
  const uri = buildNewTaskDeepLinkUri({
    project: o.scope ?? o.project,
    branch: o.branch,
    prompt: prompt || undefined,
    issue: o.issue,
    source: 'cli',
  })
  return openDeepLinkInDesktop(uri, { json: o.json, runner })
}

export async function ticketDesktopHandoff(
  o: Opts,
  rest: string[],
  runner?: DesktopCommandRunner,
): Promise<number> {
  const [sub, ...args] = rest
  if (sub === 'open') {
    if (args.length !== 1 || !args[0]?.trim()) {
      throw new UsageError('superagent ticket open <ticket>')
    }
    return openDeepLinkInDesktop(buildTicketDeepLinkUri(args[0]), { json: o.json, runner })
  }
  if (sub === 'messages') {
    if (args.length !== 1 || !args[0]?.trim()) {
      throw new UsageError('superagent ticket messages <ticket> --desktop')
    }
    return openDeepLinkInDesktop(buildTicketDeepLinkUri(args[0]), { json: o.json, runner })
  }
  throw new UsageError(
    'use `superagent ticket open <ticket>` to open a ticket in SuperAgent desktop',
  )
}

export async function planDesktopHandoff(
  o: Opts,
  rest: string[],
  runner?: DesktopCommandRunner,
): Promise<number> {
  const [sub, ...args] = rest
  if (sub === 'open' || sub === 'show') {
    if (args.length !== 1 || !args[0]?.trim()) {
      throw new UsageError(`superagent plan ${sub} <id|slug>${sub === 'show' ? ' --desktop' : ''}`)
    }
    return openDeepLinkInDesktop(buildPlanDeepLinkUri(args[0]), { json: o.json, runner })
  }
  throw new UsageError('use `superagent plan open <id|slug>` to open a plan in SuperAgent desktop')
}
