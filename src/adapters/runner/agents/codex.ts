// Codex Adapter: `codex exec --json` per turn (JSONL events, codex-rs/exec/src/exec_events.rs);
// continuity via `codex exec resume <thread_id>`. Verified against codex-cli 0.160.1.
import { cp, mkdir, readFile, stat, writeFile } from 'node:fs/promises'
import { dirname, join, relative, resolve, sep } from 'node:path'
import type { CodexSandboxPolicy } from '../../../protocol/assignment.ts'
import { isReadOnlyContext, type AgentEvent, type AssignmentContext } from './adapter.ts'
import {
  CliAgent,
  classifyError,
  stripAnsi,
  withInstructions,
  type CliHandle,
  type TurnMode,
  type TurnReader,
} from './cli-agent.ts'
import {
  extractTodoItems,
  extractToolErrorDetail,
  extractToolInputSummary,
  extractToolOutputPreview,
  extractToolTarget,
  summarizeFileChanges,
} from './tool-summary.ts'

export interface CodexOptions {
  bin?: string
  model?: string
  effort?: string
  sandboxPolicy?: CodexSandboxPolicy
  profileEnv?: Record<string, string>
  extraArgs?: string[]
}

function stripCodexSandboxFlags(args: readonly string[]): string[] {
  const out: string[] = []
  for (let i = 0; i < args.length; i++) {
    const token = args[i]
    if (token === '-s' || token === '--sandbox') {
      i++
      continue
    }
    if (token.startsWith('--sandbox=') || token.startsWith('-s=')) {
      continue
    }
    out.push(token)
  }
  return out
}

export class CodexAdapter extends CliAgent {
  kind = 'codex'
  model?: string
  effort?: string
  sandboxPolicy?: CodexSandboxPolicy
  extraArgs: string[]

  constructor(opts: CodexOptions = {}) {
    super(opts.bin ?? 'codex', opts.profileEnv)
    this.model = opts.model
    this.effort = opts.effort
    this.sandboxPolicy = opts.sandboxPolicy
    this.extraArgs = opts.extraArgs ?? []
  }

  // Codex names the thread itself (thread.started); until then a run cannot be resumed.
  protected newRef(): string {
    return ''
  }

  protected override async probeAuth(
    env: NodeJS.ProcessEnv,
  ): Promise<{ authStatus: 'authenticated' | 'unauthenticated' | 'unknown'; authDetail?: string }> {
    if (env.OPENAI_API_KEY?.trim()) {
      return { authStatus: 'authenticated', authDetail: 'OPENAI_API_KEY set' }
    }
    if (env.CODEX_API_KEY?.trim()) {
      return { authStatus: 'authenticated', authDetail: 'CODEX_API_KEY set' }
    }
    const res = await this.execProbe(['login', 'status'], env, 4_000)
    if (res.timedOut) {
      return { authStatus: 'unknown', authDetail: 'login status check timed out' }
    }
    const cleanOut = stripAnsi(res.stdout).trim()
    const cleanErr = stripAnsi(res.stderr).trim()
    if (cleanOut.startsWith('{')) {
      try {
        const parsed = JSON.parse(cleanOut) as { loggedIn?: unknown; authenticated?: unknown }
        const flag =
          typeof parsed.loggedIn === 'boolean'
            ? parsed.loggedIn
            : typeof parsed.authenticated === 'boolean'
              ? parsed.authenticated
              : undefined
        if (flag !== undefined) {
          return flag
            ? { authStatus: 'authenticated', authDetail: 'CLI session active' }
            : { authStatus: 'unauthenticated', authDetail: 'not logged in (run `codex login`)' }
        }
      } catch {
        // Fall through to plain-text parsing.
      }
    }
    const combined = [cleanOut, cleanErr].filter(Boolean).join('\n')
    if (
      /unknown (?:command|subcommand|option)|unrecognized (?:command|subcommand|option)|invalid (?:command|option)/i.test(
        combined,
      )
    ) {
      return { authStatus: 'unknown' }
    }
    if (
      /not logged in|not authenticated|unauthenticated|logged out|please log in|login required/i.test(
        combined,
      )
    ) {
      return { authStatus: 'unauthenticated', authDetail: 'not logged in (run `codex login`)' }
    }
    if (res.ok && /\blogged in\b|\bauthenticated\b/i.test(combined)) {
      return { authStatus: 'authenticated', authDetail: 'CLI session active' }
    }
    return { authStatus: 'unknown' }
  }

  protected override env(ctx: AssignmentContext, base: NodeJS.ProcessEnv): NodeJS.ProcessEnv {
    let next = base
    if (ctx.debugMcp) {
      next = { ...next, SA_DEBUG_MCP_TOKEN: ctx.debugMcp.token }
    }
    for (const srv of ctx.externalMcps ?? []) {
      if (srv.transport === 'stdio' && srv.env) {
        for (const [k, v] of Object.entries(srv.env)) {
          const envKey = `SA_MCP_${safeCodexEnvSegment(srv.id)}_${k}`
          next = { ...next, [envKey]: v }
        }
      }
    }
    return next
  }

  protected args(ctx: AssignmentContext, prompt: string, ref: string, mode: TurnMode): string[] {
    // Per-assignment reasoning effort (`-c model_reasoning_effort="<effort>"`) follows the
    // codex-cli 0.160.1 `exec` / `exec resume` contract (`off` maps to Codex's `none`).
    const effectiveEffort = ctx.effort ?? this.effort
    const codexEffort = effectiveEffort === 'off' ? 'none' : effectiveEffort
    const debugMcpArgs = ctx.debugMcp
      ? [
          '-c',
          `mcp_servers.superagent_debug.command=${JSON.stringify(process.execPath)}`,
          '-c',
          `mcp_servers.superagent_debug.args=${JSON.stringify([ctx.debugMcp.cliEntry?.trim() || DEFAULT_CLI_ENTRY, 'mcp', '--hub', ctx.debugMcp.hubUrl])}`,
          '-c',
          'mcp_servers.superagent_debug.env_vars=["SA_DEBUG_MCP_TOKEN"]',
        ]
      : []
    const externalMcpArgs: string[] = []
    for (const srv of ctx.externalMcps ?? []) {
      const safeKey = safeCodexMcpKey(srv.id)
      if (srv.transport === 'stdio' && srv.command) {
        externalMcpArgs.push('-c', `mcp_servers.${safeKey}.command=${JSON.stringify(srv.command)}`)
        if (srv.args?.length) {
          externalMcpArgs.push('-c', `mcp_servers.${safeKey}.args=${JSON.stringify(srv.args)}`)
        }
        if (srv.env && Object.keys(srv.env).length) {
          const envVars = Object.keys(srv.env).map(
            (k) => `SA_MCP_${safeCodexEnvSegment(srv.id)}_${k}`,
          )
          externalMcpArgs.push('-c', `mcp_servers.${safeKey}.env_vars=${JSON.stringify(envVars)}`)
        }
      } else if (srv.transport === 'http' && srv.url) {
        externalMcpArgs.push('-c', `mcp_servers.${safeKey}.url=${JSON.stringify(srv.url)}`)
      }
    }
    const readOnly = isReadOnlyContext(ctx) || ctx.sandboxPolicy === 'read-only'
    const effectiveExtraArgs =
      readOnly || ctx.sandboxPolicy ? stripCodexSandboxFlags(this.extraArgs) : this.extraArgs
    const common = [
      '--json',
      '--skip-git-repo-check',
      ...(this.model ? ['-m', this.model] : []),
      ...(codexEffort ? ['-c', `model_reasoning_effort="${codexEffort}"`] : []),
      ...debugMcpArgs,
      ...externalMcpArgs,
      ...effectiveExtraArgs,
    ]
    // Read-only review/plan contexts always get `read-only` regardless of profile sandboxPolicy.
    // Legacy profiles without sandboxPolicy fall back to `danger-full-access`.
    // New/fork turns use `-s <sandbox>` (verified against codex-cli 0.160.1).
    const sandbox = readOnly
      ? 'read-only'
      : (ctx.sandboxPolicy ?? this.sandboxPolicy ?? 'danger-full-access')
    if (mode === 'new' || mode === 'fork')
      return ['exec', ...common, '-C', ctx.dir, '-s', sandbox, '--', withInstructions(prompt)]
    // `exec resume` takes neither -C nor -s: the process cwd is the workspace, and the sandbox
    // override is passed via `-c sandbox_mode="<sandbox>"` (codex-cli 0.160.1 config override
    // syntax; live CLI smoke verification for mid-session `sandbox_mode` changes on `exec resume`
    // awaits a non-sandbox environment with `codex` installed).
    return ['exec', 'resume', ...common, '-c', `sandbox_mode="${sandbox}"`, ref, prompt]
  }

  protected reader(h: CliHandle): TurnReader {
    let lastText = ''
    let failure: string | undefined
    let lastError: string | undefined
    const startedTools = new Set<string>()
    const startedReasoning = new Set<string>()
    const redactVerbose = h.ctx.redactVerbose === true
    return {
      line(msg): AgentEvent[] {
        switch (msg.type) {
          case 'thread.started':
            h.ref = String(msg.thread_id)
            return [{ type: 'session', ref: h.ref }]
          case 'item.started':
            return handleItemStarted(msg.item)
          case 'item.completed':
            return handleItemCompleted(msg.item)
          case 'turn.completed': {
            const u = msg.usage ?? {}
            // Codex reports the thread's running total, not this turn's.
            return [
              {
                type: 'usage',
                inputTokens: u.input_tokens ?? 0,
                outputTokens: (u.output_tokens ?? 0) + (u.reasoning_output_tokens ?? 0),
                cumulative: true,
              },
            ]
          }
          case 'turn.failed':
            failure = msg.error?.message ?? 'turn failed'
            return []
          case 'error':
            lastError = msg.message
            return []
        }
        return []
      },
      end(code, stderr) {
        if (failure || code !== 0) {
          return {
            ok: false,
            error: classifyError(
              failure ?? lastError ?? (stderr.trim() || `codex exited with ${code}`),
            ),
          }
        }
        return { ok: true, text: lastText }
      },
    }

    function parseTool(it: any): {
      name: string
      callId?: string
      target?: string
      inputSummary?: string
      ok: boolean
      detail?: string
      output?: string
    } | null {
      const callId = typeof it?.id === 'string' && it.id ? it.id : undefined
      switch (it?.type) {
        case 'command_execution': {
          const target = extractToolTarget('shell', { command: it.command })
          const inputSummary = redactVerbose
            ? undefined
            : extractToolInputSummary('shell', { command: it.command })
          const exitCode = typeof it.exit_code === 'number' ? it.exit_code : undefined
          const ok = it.status !== 'failed' && (exitCode === undefined || exitCode === 0)
          const detail = ok
            ? undefined
            : extractToolErrorDetail(
                exitCode !== undefined
                  ? `exit ${exitCode}${it.aggregated_output ? `: ${it.aggregated_output}` : ''}`
                  : (it.aggregated_output ?? it.error),
              )
          const output = redactVerbose
            ? undefined
            : extractToolOutputPreview('shell', it.aggregated_output)
          return { name: 'shell', callId, target, inputSummary, ok, detail, output }
        }
        case 'file_change': {
          const target = summarizeFileChanges(it.changes)
          const ok = it.status !== 'failed'
          const detail = ok ? undefined : extractToolErrorDetail(it.error ?? it.message)
          const output =
            !redactVerbose && Array.isArray(it.changes) && it.changes.length > 0
              ? it.changes
                  .slice(0, 30)
                  .map((c: any) => `${String(c?.kind ?? 'change')} ${String(c?.path ?? '')}`.trim())
                  .filter(Boolean)
                  .join('\n') || undefined
              : undefined
          return { name: 'edit', callId, target, ok, detail, output }
        }
        case 'mcp_tool_call': {
          const name = [it.server, it.tool].filter(Boolean).join('.') || 'mcp'
          const target = extractToolTarget(String(it.tool ?? 'mcp'), it.arguments)
          const inputSummary = redactVerbose
            ? undefined
            : extractToolInputSummary(name, it.arguments)
          const ok = !it.error && it.status !== 'failed'
          const detail = ok ? undefined : extractToolErrorDetail(it.error ?? it.result)
          const output = redactVerbose ? undefined : extractToolOutputPreview(name, it.result)
          return { name, callId, target, inputSummary, ok, detail, output }
        }
        case 'web_search': {
          const target =
            typeof it.query === 'string' && it.query.trim() ? it.query.trim() : undefined
          const ok = it.status !== 'failed'
          return { name: 'web_search', callId, target, ok }
        }
      }
      return null
    }

    function handleItemStarted(it: any): AgentEvent[] {
      if (it?.type === 'reasoning') {
        if (typeof it.id === 'string' && it.id) startedReasoning.add(it.id)
        const text =
          !redactVerbose && typeof it.text === 'string' && it.text.trim()
            ? it.text.trim()
            : undefined
        return [{ type: 'thinking', ...(text ? { text } : {}) }]
      }
      if (it?.type === 'todo_list') {
        const todos = extractTodoItems('todo_list', it)
        return todos ? [{ type: 'todo', todos }] : []
      }
      const parsed = parseTool(it)
      if (!parsed) return []
      if (parsed.callId) startedTools.add(parsed.callId)
      return [
        {
          type: 'tool',
          name: parsed.name,
          ...(parsed.callId ? { callId: parsed.callId } : {}),
          ...(parsed.target ? { target: parsed.target } : {}),
          ...(parsed.inputSummary ? { inputSummary: parsed.inputSummary } : {}),
        },
      ]
    }

    function handleItemCompleted(it: any): AgentEvent[] {
      if (it?.type === 'agent_message') {
        lastText = String(it.text ?? '')
        return lastText ? [{ type: 'text', text: lastText }] : []
      }
      if (it?.type === 'reasoning') {
        const text =
          !redactVerbose && typeof it.text === 'string' && it.text.trim()
            ? it.text.trim()
            : undefined
        if (typeof it.id === 'string' && it.id && startedReasoning.has(it.id)) {
          return text ? [{ type: 'thinking', text }] : []
        }
        return [{ type: 'thinking', ...(text ? { text } : {}) }]
      }
      if (it?.type === 'todo_list') {
        const todos = extractTodoItems('todo_list', it)
        return todos ? [{ type: 'todo', todos }] : []
      }
      const parsed = parseTool(it)
      if (!parsed) return []
      if (parsed.callId && startedTools.has(parsed.callId)) {
        return [
          {
            type: 'tool_result',
            callId: parsed.callId,
            name: parsed.name,
            ...(parsed.target ? { target: parsed.target } : {}),
            ...(parsed.inputSummary ? { inputSummary: parsed.inputSummary } : {}),
            ok: parsed.ok,
            ...(parsed.detail ? { detail: parsed.detail } : {}),
            ...(parsed.output ? { output: parsed.output } : {}),
          },
        ]
      }
      const out: AgentEvent[] = [
        {
          type: 'tool',
          name: parsed.name,
          ...(parsed.callId ? { callId: parsed.callId } : {}),
          ...(parsed.target ? { target: parsed.target } : {}),
          ...(parsed.inputSummary ? { inputSummary: parsed.inputSummary } : {}),
        },
      ]
      if (parsed.callId) {
        out.push({
          type: 'tool_result',
          callId: parsed.callId,
          name: parsed.name,
          ...(parsed.target ? { target: parsed.target } : {}),
          ...(parsed.inputSummary ? { inputSummary: parsed.inputSummary } : {}),
          ok: parsed.ok,
          ...(parsed.detail ? { detail: parsed.detail } : {}),
          ...(parsed.output ? { output: parsed.output } : {}),
        })
      }
      return out
    }
  }

  // Codex reads repo-scope Skills from `.agents/skills` (codex-rs/ext/skills/src/host_roots.rs).
  // Record staged skill directories in `.git/info/exclude` instead of writing `.gitignore` so
  // we never touch tracked workspace files or hide the user's own untracked skills.
  protected override async installSkills(ctx: AssignmentContext): Promise<void> {
    const root = join(ctx.dir, '.agents', 'skills')
    await mkdir(root, { recursive: true })
    const stagedDirs = await Promise.all(
      (ctx.skills ?? []).map(async (s) => {
        const dest = join(root, s.name.replace(/\//g, '-'))
        await cp(s.dir, dest, { recursive: true })
        return dest
      }),
    )
    if (stagedDirs.length > 0) {
      const git = await findGitExclude(ctx.dir)
      if (git) {
        const patterns = stagedDirs.map(
          (d) => `/${relative(git.repoRoot, d).split(sep).join('/')}/`,
        )
        await appendGitExcludes(git.excludeFile, patterns)
      }
    }
  }
}

const DEFAULT_CLI_ENTRY = resolve(import.meta.dirname, '../../../../clients/cli/main.ts')

function safeCodexMcpKey(id: string): string {
  return (
    id
      .toLowerCase()
      .replace(/[^a-z0-9_]+/g, '_')
      .replace(/^_+|_+$/g, '') || 'external'
  )
}

function safeCodexEnvSegment(id: string): string {
  return id.toUpperCase().replace(/[^A-Z0-9_]+/g, '_')
}

async function findGitExclude(
  startDir: string,
): Promise<{ repoRoot: string; excludeFile: string } | null> {
  let cur = resolve(startDir)
  while (true) {
    const dotGit = join(cur, '.git')
    let st
    try {
      st = await stat(dotGit)
    } catch {
      st = null
    }
    if (st) {
      if (st.isDirectory()) {
        return { repoRoot: cur, excludeFile: join(dotGit, 'info', 'exclude') }
      }
      if (st.isFile()) {
        const m = /^gitdir:\s*(.+)$/m.exec(await readFile(dotGit, 'utf8'))
        if (!m) return null
        const gitDir = resolve(cur, m[1].trim())
        const commonDirFile = join(gitDir, 'commondir')
        let commonDir = gitDir
        try {
          commonDir = resolve(gitDir, (await readFile(commonDirFile, 'utf8')).trim())
        } catch {
          // No commondir file; fall back to gitDir.
        }
        return { repoRoot: cur, excludeFile: join(commonDir, 'info', 'exclude') }
      }
      return null
    }
    const parent = dirname(cur)
    if (parent === cur) return null
    cur = parent
  }
}

async function appendGitExcludes(excludeFile: string, patterns: string[]): Promise<void> {
  await mkdir(dirname(excludeFile), { recursive: true })
  let existing = ''
  try {
    existing = await readFile(excludeFile, 'utf8')
  } catch {
    existing = ''
  }
  const lines = new Set(
    existing
      .split(/\r?\n/)
      .map((l) => l.trim())
      .filter(Boolean),
  )
  const missing = patterns.filter((p) => !lines.has(p))
  if (missing.length === 0) return
  const prefix = existing.length > 0 && !existing.endsWith('\n') ? '\n' : ''
  await writeFile(excludeFile, `${existing}${prefix}${missing.join('\n')}\n`)
}
