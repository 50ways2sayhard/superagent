// End-to-end harness: the `superagent` binary as a black box on a fresh machine (own HOME and
// PATH), with fake agent CLIs on that PATH. Tests see only CLI output, exit codes and files.
import type { TestContext } from 'node:test'
import { execFile, spawn } from 'node:child_process'
import {
  appendFileSync,
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'

const CLI = resolve(import.meta.dirname, '../../clients/cli/main.ts')

// Real processes and real time: allow more than the suite's default per-test timeout.
export const E2E = { timeout: 30_000 }

export interface Machine {
  root: string
  // ~/.superagent
  dir: string
  env: NodeJS.ProcessEnv
  // Runs when the test ends, latest first, before the home is removed.
  onCleanup(fn: () => unknown): void
}

// A machine with only the given agent CLIs on PATH (plus node itself), and a fresh home. When the
// test ends its processes are stopped and the home is removed; a failed test keeps it to look at.
export function machine(t: TestContext, agents: Record<string, string>): Machine {
  const root = mkdtempSync(join(tmpdir(), 'sa-e2e-'))
  const cleanups: (() => unknown)[] = []
  t.after(async () => {
    for (const fn of cleanups.reverse()) await fn()
    if (t.passed) rmSync(root, { recursive: true, force: true })
    else t.diagnostic(`kept ${root}`)
  })
  const bin = join(root, 'bin')
  mkdirSync(bin)
  for (const [name, script] of Object.entries(agents)) {
    const p = join(bin, name)
    writeFileSync(p, script)
    chmodSync(p, 0o755)
  }
  const env = {
    ...process.env,
    HOME: root,
    PATH: `${bin}:${dirname(process.execPath)}`,
    SA_CLIENT_CONFIG: join(root, '.superagent', 'client.json'),
    SA_HUB: '',
    SA_TOKEN: '',
  }
  return { root, dir: join(root, '.superagent'), env, onCleanup: (fn) => cleanups.push(fn) }
}

export function sa(
  args: string[],
  env: NodeJS.ProcessEnv,
  cwd?: string,
): Promise<{ code: number; out: string; err: string }> {
  return new Promise((done) =>
    execFile(
      process.execPath,
      ['--no-warnings', CLI, ...args],
      { env, ...(cwd ? { cwd } : {}) },
      (err, out, errOut) =>
        done({ code: err ? Number((err as { code?: number }).code ?? 1) : 0, out, err: errOut }),
    ),
  )
}

// Starts a long-running `superagent` command (serve, runner run) on the machine and stops it when
// the test ends. kill() stops it early, e.g. SIGKILL to take the Hub down without a clean shutdown.
export function background(m: Machine, args: string[]) {
  const child = spawn(process.execPath, ['--no-warnings', CLI, ...args], {
    env: m.env,
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  let log = ''
  child.stdout.on('data', (d) => (log += d))
  child.stderr.on('data', (d) => (log += d))
  const kill = (signal: NodeJS.Signals = 'SIGTERM') =>
    new Promise<void>((r) =>
      child.exitCode !== null || child.signalCode !== null
        ? r()
        : (child.once('exit', () => r()), child.kill(signal)),
    )
  m.onCleanup(() => kill())
  return { log: () => log, kill }
}

export async function freePort(): Promise<number> {
  const s = createServer()
  await new Promise<void>((r) => s.listen(0, '127.0.0.1', r))
  const port = (s.address() as { port: number }).port
  await new Promise<void>((r) => s.close(() => r()))
  return port
}

export async function waitFor(
  check: () => Promise<boolean> | boolean,
  what: () => string,
  ms = 8000,
) {
  const end = Date.now() + ms
  while (Date.now() < end) {
    if (await check()) return
    await new Promise((r) => setTimeout(r, 100))
  }
  throw new Error(`timed out waiting for ${what()}`)
}

// `superagent init` + `superagent serve`, with hub.yaml `timing` shrunk so retries take
// milliseconds (`timing` adds or overrides keys) and, given `settings`, that text as the Hub's
// capabilities.yaml, and `hubYaml` appended to hub.yaml as is; `files` are written into ~/.superagent first.
// Resolves once the Hub answers.
export async function hubUp(
  m: Machine,
  {
    init = [] as string[],
    timing = {} as Record<string, number>,
    settings = '',
    hubYaml = '',
    files = {} as Record<string, string>,
  } = {},
) {
  const port = await freePort()
  const r = await sa(
    ['init', '--admin', 'me', '--port', String(port), '--no-start', '--no-project', ...init],
    m.env,
  )
  if (r.code !== 0) throw new Error(`init failed: ${r.err}`)
  const t = { retry_base_ms: 100, retry_max_ms: 200, ...timing }
  appendFileSync(
    join(m.dir, 'hub.yaml'),
    'timing:\n' +
      Object.entries(t)
        .map(([k, v]) => `  ${k}: ${v}\n`)
        .join(''),
  )
  if (settings) {
    writeFileSync(join(m.dir, 'capabilities.yaml'), settings)
    appendFileSync(join(m.dir, 'hub.yaml'), 'settings: capabilities.yaml\n')
  }
  if (hubYaml) appendFileSync(join(m.dir, 'hub.yaml'), hubYaml + '\n')
  for (const [name, content] of Object.entries(files)) writeFileSync(join(m.dir, name), content)
  return serve(m)
}

export async function serve(m: Machine) {
  const hub = background(m, ['serve'])
  await waitFor(
    async () => (await sa(['status'], m.env)).code === 0,
    () => `hub to start:\n${hub.log()}`,
  )
  return hub
}

// What a scripted agent does on one run: deliver a report, fail, or start and then hang
// (writing its pid to ~/agent-hanging.pid) until killed.
export type AgentStep = (
  | {
      report: {
        status: string
        summary: string
        verdict?: 'approve' | 'changes'
        deliverable?: { title?: string; body: string; links?: string[] }
        emit?: { key: string; topic: string; text: string }[]
        later?: { key: string; after_seconds?: number; about: string }
      }
    }
  | { fail: string }
  | { hang: true }
) & {
  // Taken whenever the prompt matches this pattern, whatever the run's position.
  when?: string
}

// A fake `claude` that prints Claude Code's stream-json. Its n-th run follows the n-th step of
// ~/agent-plan.json (the last step repeats) and logs its argv and installed skills to
// ~/agent-calls.jsonl.
export const scriptedClaude = `#!/usr/bin/env node
const fs = require('fs'), path = require('path')
if (process.argv.includes('--version')) { console.log('2.1.311 (Claude Code)'); process.exit(0) }
if (process.argv[2] === 'auth' && process.argv[3] === 'status') { console.log(JSON.stringify({ loggedIn: true, authMethod: 'claude.ai' })); process.exit(0) }
const home = process.env.HOME
const argv = process.argv.slice(2)
// Skills arrive as a --plugin-dir; record each one's SKILL.md as the agent would see it.
const plugin = argv.indexOf('--plugin-dir') >= 0 ? path.join(argv[argv.indexOf('--plugin-dir') + 1], 'skills') : undefined
const skills = plugin ? Object.fromEntries(fs.readdirSync(plugin).map((s) => [s, fs.readFileSync(path.join(plugin, s, 'SKILL.md'), 'utf8')])) : {}
fs.appendFileSync(path.join(home, 'agent-calls.jsonl'), JSON.stringify({ argv, skills }) + '\\n')
const plan = JSON.parse(fs.readFileSync(path.join(home, 'agent-plan.json'), 'utf8'))
const n = fs.readFileSync(path.join(home, 'agent-calls.jsonl'), 'utf8').trim().split('\\n').length
const prompt = argv[argv.indexOf('-p') + 1] || ''
const step = plan.find((s) => s.when && new RegExp(s.when).test(prompt)) ?? plan.filter((s) => !s.when)[Math.min(n, plan.filter((s) => !s.when).length) - 1]
const flag = (name) => (argv.indexOf(name) >= 0 ? argv[argv.indexOf(name) + 1] : undefined)
const session = flag('--session-id') ?? flag('--resume')
const out = (o) => console.log(JSON.stringify(o))
if (step.fail) { console.error(step.fail); process.exit(1) }
out({ type: 'system', subtype: 'init', session_id: session })
if (step.hang) {
  out({ type: 'assistant', message: { content: [{ type: 'text', text: 'working...' }] } })
  fs.writeFileSync(path.join(home, 'agent-hanging.pid'), String(process.pid))
  setInterval(() => {}, 1000)
} else {
  const block = '\`\`\`superagent-report\\n' + JSON.stringify(step.report) + '\\n\`\`\`'
  out({ type: 'result', subtype: 'success', is_error: false, result: block, usage: { input_tokens: 1, output_tokens: 1 } })
}
`

// A hanging run outlives a killed Hub, so it is stopped when the test ends.
export function planAgent(m: Machine, steps: AgentStep[]) {
  writeFileSync(join(m.root, 'agent-plan.json'), JSON.stringify(steps))
  if (!steps.some((s) => 'hang' in s)) return
  const pidFile = join(m.root, 'agent-hanging.pid')
  m.onCleanup(() => {
    // An empty file reads as pid 0, and kill(0) would signal this test's own process group.
    const pid = existsSync(pidFile) ? Number(readFileSync(pidFile, 'utf8')) : 0
    if (pid > 0)
      try {
        process.kill(pid)
      } catch {}
  })
}

export function agentCalls(m: Machine): { argv: string[]; skills: Record<string, string> }[] {
  const log = join(m.root, 'agent-calls.jsonl')
  return existsSync(log)
    ? readFileSync(log, 'utf8')
        .trim()
        .split('\n')
        .map((l) => JSON.parse(l))
    : []
}

export function argOf(argv: string[], name: string): string | undefined {
  const i = argv.indexOf(name)
  return i >= 0 ? argv[i + 1] : undefined
}

export const ticketIn = (text: string) => /T-[0-9a-f]{8}/.exec(text)?.[0]
