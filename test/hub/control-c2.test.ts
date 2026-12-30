// C2 conversational control-plane tests:
// - Human-readable short names & scratchRoot workspace for unaffiliated tickets vs project root for local projects
// - sa_files(search / list_dir / read_snippet) with 200-line/16KiB cap & sensitive/traversal/symlink guards
// - sa_ui(open_file / open_directory / open_terminal / open_ticket / open_plan / navigate / update_prefs)
// - Scoped `ui.action` WS delivery to originating `clientSessionId` (no cross-window broadcast) & persisted `uiLinks`
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { RouteDecision, SessionEngine } from '../../src/hub/session/types.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import type { ProjectConfig, RoleConfig } from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import {
  defaultClientSources,
  FakeGitHub,
  ScriptedAgent,
  readyWithPr,
  tempDbPath,
} from '../support/fakes.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'

class ToolCallingSession implements MainSession {
  engine!: SessionEngine
  onRoute?: (
    c: Candidate,
    engine: SessionEngine,
  ) => Promise<RouteDecision[] | void> | RouteDecision[] | void
  plan: (c: Candidate) => RouteDecision[] = (c) => [{ triggerId: c.triggerId, decision: 'accept' }]
  bind(e: SessionEngine) {
    this.engine = e
  }
  async route(candidates: Candidate[]): Promise<Route[]> {
    for (const c of candidates) {
      const decisions = (await this.onRoute?.(c, this.engine)) ?? this.plan(c)
      if (decisions.length) this.engine.route(decisions)
    }
    return candidates.map((c) => {
      const d = this.engine.decisionFor(c.triggerId)!
      return {
        triggerId: c.triggerId,
        decision: d.decision,
        ...(d.note ? { note: d.note } : {}),
      } as Route
    })
  }
}

const PROFILES: ProfileInfo[] = [
  {
    id: 'claude-default',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    capabilities: ['tools:write'],
    model: 'claude-sonnet-4-5',
    satisfies: ['coder.high'],
  },
]

const ROLES: RoleConfig[] = [
  {
    name: 'coder',
    prompt: 'Write clean code.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-sonnet-4-5' },
    workers: ['claude-default'],
    collaboration: 'solo',
  },
]

function makeWorkspaceFixture() {
  const root = mkdtempSync(join(tmpdir(), 'sa-c2-'))
  const projDir = join(root, 'superagent-proj')
  const scratchRoot = join(root, 'docs-workspaces')
  const outsideDir = join(root, 'outside')
  mkdirSync(join(projDir, 'src', 'hub'), { recursive: true })
  mkdirSync(join(projDir, 'src', 'other'), { recursive: true })
  mkdirSync(scratchRoot, { recursive: true })
  mkdirSync(outsideDir, { recursive: true })

  const lines = Array.from({ length: 260 }, (_, i) => `export const line_${i + 1} = ${i + 1}`)
  writeFileSync(join(projDir, 'src', 'hub', 'hub.ts'), lines.join('\n'))
  writeFileSync(join(projDir, 'src', 'hub', 'utils.ts'), 'export const a = 1\n')
  writeFileSync(join(projDir, 'src', 'other', 'utils.ts'), 'export const b = 2\n')
  writeFileSync(join(projDir, '.env'), 'SECRET_KEY=topsecret\n')
  writeFileSync(join(outsideDir, 'other.txt'), 'outside\n')
  symlinkSync(join(outsideDir, 'other.txt'), join(projDir, 'escape-link.txt'))

  return { root, projDir, scratchRoot, outsideDir }
}

function makeHub(opts: {
  projDir: string
  scratchRoot: string
  session?: ToolCallingSession
  agent?: ScriptedAgent
}) {
  const dbPath = tempDbPath()
  const workRoot = tempDbPath() + '.work'
  const session = opts.session ?? new ToolCallingSession()
  const agent = opts.agent ?? new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/99'))
  const runner = new Runner({
    agent,
    workRoot,
    scratchRoot: opts.scratchRoot,
    profiles: PROFILES,
  })
  const projects: ProjectConfig[] = [
    {
      id: 'proj-sa',
      name: 'superagent',
      kind: 'local',
      path: opts.projDir,
      ownerRole: 'coder',
      description: 'Main SuperAgent repo',
    },
  ]
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice', 'bob'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: session,
    executor: runner,
    roles: ROLES,
    projects,
  })
  const db = new DatabaseSync(dbPath)
  const aliceToken = hub.users.add('alice', { admin: true })
  const bobToken = hub.users.add('bob', { admin: false })
  return { hub, db, session, agent, aliceToken, bobToken }
}

function guiDirect(login: string, text: string, reqId: string, clientSessionId?: string): GuiEvent {
  return {
    source: 'gui',
    kind: 'instruct',
    requestId: reqId,
    login,
    text,
    ...(clientSessionId ? { clientSessionId } : {}),
  }
}

test('C2 workspaces: unaffiliated tickets use human-readable short_name under scratchRoot; local project tickets use project root', async () => {
  const { projDir, scratchRoot } = makeWorkspaceFixture()
  const { hub, agent } = makeHub({ projDir, scratchRoot })

  // 1. Unaffiliated ticket (no @project) -> human-readable short_name under scratchRoot.
  hub.receive(guiDirect('alice', 'Summarize API docs', 'req-scratch'))
  await hub.drain()

  const scratchTicket = hub.tickets()[0]
  assert.match(scratchTicket.shortName, /^\d{4}-\d{2}-\d{2}-summarize-api-docs$/)
  assert.equal(agent.starts[0].dir, join(scratchRoot, scratchTicket.shortName))

  // 2. Local project ticket (@superagent) -> runs directly in project root.
  hub.receive(guiDirect('alice', '@superagent fix hub routing', 'req-proj'))
  await hub.drain()

  assert.equal(agent.starts[1].dir, projDir)

  await hub.close()
})

test('C2 sa_files: search, list_dir, read_snippet (200-line cap), and security blocks on .env / traversal / symlinks', async () => {
  const { projDir, scratchRoot } = makeWorkspaceFixture()
  const { hub, db, session } = makeHub({ projDir, scratchRoot })

  hub.receive(guiDirect('alice', '查文件', 'req-files'))
  const tid = (
    db
      .prepare(
        "SELECT id FROM trigger WHERE disposition = 'queued' ORDER BY received_at DESC LIMIT 1",
      )
      .get() as { id: string }
  ).id
  const ctrl = session.engine.control!

  // Search excludes .env
  const searchRes = (await ctrl.files(tid, {
    action: 'search',
    project: '@superagent',
    query: 'hub',
  })) as {
    ok: boolean
    matches: { name: string; path: string }[]
  }
  assert.equal(searchRes.ok, true)
  assert.ok(searchRes.matches.some((m) => m.name === 'hub.ts'))

  const envSearch = (await ctrl.files(tid, {
    action: 'search',
    project: '@superagent',
    query: '.env',
  })) as {
    ok: boolean
    matches: { name: string }[]
  }
  assert.equal(envSearch.ok, true)
  assert.equal(
    envSearch.matches.some((m) => m.name === '.env'),
    false,
  )

  // list_dir excludes .env
  const dirRes = (await ctrl.files(tid, {
    action: 'list_dir',
    project: '@superagent',
    showHidden: true,
  })) as {
    ok: boolean
    entries: { name: string }[]
  }
  assert.equal(dirRes.ok, true)
  assert.equal(
    dirRes.entries.some((e) => e.name === '.env'),
    false,
  )

  // read_snippet caps at 200 lines
  const snippet = (await ctrl.files(tid, {
    action: 'read_snippet',
    project: '@superagent',
    path: 'src/hub/hub.ts',
    startLine: 10,
    endLine: 260,
  })) as {
    ok: boolean
    startLine: number
    endLine: number
    totalLines: number
    truncated: boolean
    content: string
  }
  assert.equal(snippet.ok, true)
  assert.equal(snippet.startLine, 10)
  assert.equal(snippet.endLine, 209)
  assert.equal(snippet.totalLines, 260)
  assert.equal(snippet.truncated, true)
  assert.match(snippet.content, /export const line_10 = 10/)

  // Security blocks: .env & symlink escape
  const envRead = await ctrl.files(tid, {
    action: 'read_snippet',
    project: '@superagent',
    path: '.env',
  })
  assert.equal(envRead.ok, false)
  assert.equal(envRead.code, 'SENSITIVE_FILE')

  const symRead = await ctrl.files(tid, {
    action: 'read_snippet',
    project: '@superagent',
    path: 'escape-link.txt',
  })
  assert.equal(symRead.ok, false)
  assert.equal(symRead.code, 'OUTSIDE_WHITELIST')

  await hub.close()
})

test('C2 sa_ui: scoped WS ui.action delivery (no cross-window leak), ambiguous file candidates, uiLinks persistence, and terminal RBAC/L2 guard', async () => {
  const { projDir, scratchRoot } = makeWorkspaceFixture()
  const session = new ToolCallingSession()
  const { hub, db, aliceToken } = makeHub({ projDir, scratchRoot, session })

  // Start HTTP + WS server to verify real scoped WS delivery for two concurrent client sessions.
  const api = createClientApi(hub.apiDeps)
  const server = createServer(api.clientApi)
  server.on('upgrade', api.clientWs)
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r))
  const port = (server.address() as AddressInfo).port

  const receivedWinA: Record<string, unknown>[] = []
  const receivedWinB: Record<string, unknown>[] = []
  const wsA = new WebSocket(
    `ws://127.0.0.1:${port}/api/v1/ws?token=${encodeURIComponent(aliceToken)}&clientSessionId=win-A`,
  )
  const wsB = new WebSocket(
    `ws://127.0.0.1:${port}/api/v1/ws?token=${encodeURIComponent(aliceToken)}&clientSessionId=win-B`,
  )
  await Promise.all([
    new Promise<void>((r) => wsA.addEventListener('open', () => r())),
    new Promise<void>((r) => wsB.addEventListener('open', () => r())),
  ])
  wsA.addEventListener('message', (ev) => {
    const msg = JSON.parse(String(ev.data)) as Record<string, unknown>
    if (msg.event === 'ui.action') receivedWinA.push(msg)
  })
  wsB.addEventListener('message', (ev) => {
    const msg = JSON.parse(String(ev.data)) as Record<string, unknown>
    if (msg.event === 'ui.action') receivedWinB.push(msg)
  })

  // Send instruct via HTTP with clientSessionId=win-A.
  session.onRoute = async (cand, engine) => {
    const res = await engine.control!.ui(cand.triggerId, {
      action: 'open_file',
      project: '@superagent',
      path: 'src/hub/hub.ts',
      startLine: 50,
      endLine: 60,
    })
    assert.equal(res.ok, true)
    assert.equal(res.delivered, 1)
    engine.reply(cand.threadId, '已在右侧打开 `src/hub/hub.ts` 第 50-60 行。')
    return [{ triggerId: cand.triggerId, decision: 'direct', note: 'control_direct' }]
  }

  const resp = await fetch(`http://127.0.0.1:${port}/api/v1/instruct`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      text: '打开 @superagent 里的 src/hub/hub.ts 第 50 到 60 行',
      requestId: 'req-open-file',
      clientSessionId: 'win-A',
    }),
  })
  assert.equal(resp.status, 200)
  await hub.drain()
  await new Promise((r) => setTimeout(r, 50))

  // Only win-A received the ui.action; win-B received nothing!
  assert.equal(receivedWinA.length, 1)
  assert.equal(receivedWinB.length, 0)
  assert.equal(receivedWinA[0].kind, 'open_file')
  assert.equal((receivedWinA[0].payload as { startLine: number }).startLine, 50)
  assert.equal((receivedWinA[0].payload as { endLine: number }).endLine, 60)

  // Conversation router bubble has persisted uiLinks for replay clicking.
  const convRows = db.prepare('SELECT body FROM conversation ORDER BY id').all() as {
    body: string
  }[]
  const routerEntry = convRows
    .map(
      (r) => JSON.parse(r.body) as { speaker: string; uiLinks?: { kind: string; label: string }[] },
    )
    .find((x) => x.speaker === 'router')
  assert.ok(routerEntry?.uiLinks?.length === 1)
  assert.equal(routerEntry!.uiLinks![0].kind, 'open_file')
  assert.match(routerEntry!.uiLinks![0].label, /hub\.ts:50-60/)

  // Ambiguous file match returns candidates without guessing.
  hub.receive(guiDirect('alice', '打开 utils.ts', 'req-ambig', 'win-A'))
  const ambigTid = (
    db
      .prepare(
        "SELECT id FROM trigger WHERE disposition = 'queued' ORDER BY received_at DESC LIMIT 1",
      )
      .get() as { id: string }
  ).id
  const ambigRes = (await session.engine.control!.ui(ambigTid, {
    action: 'open_file',
    path: 'utils.ts',
  })) as {
    ok: boolean
    status?: string
    candidates?: unknown[]
  }
  assert.equal(ambigRes.ok, true)
  assert.equal(ambigRes.status, 'ambiguous')
  assert.equal(ambigRes.candidates?.length, 2)

  // Terminal RBAC & L2 command guard (creates L2 proposal, does not execute before confirm).
  const cmdGuard = await session.engine.control!.ui(ambigTid, {
    action: 'open_terminal',
    project: '@superagent',
    runCommand: 'npm test',
  })
  assert.equal(cmdGuard.ok, true)
  assert.equal(cmdGuard.status, 'proposal_created')
  assert.ok(cmdGuard.proposalId)
  assert.equal(receivedWinA.filter((e) => e.kind === 'open_terminal').length, 0)

  hub.receive(guiDirect('bob', '打开终端', 'req-bob-term', 'win-B'))
  const bobTid = (
    db
      .prepare(
        "SELECT id FROM trigger WHERE disposition = 'queued' ORDER BY received_at DESC LIMIT 1",
      )
      .get() as { id: string }
  ).id
  const bobTerm = await session.engine.control!.ui(bobTid, {
    action: 'open_terminal',
    project: '@superagent',
  })
  assert.equal(bobTerm.ok, false)
  assert.equal(bobTerm.code, 'ADMIN_ONLY')

  // navigate & update_prefs work cleanly; deprecated 'welcome' section is rejected.
  const welcomeNavRes = await session.engine.control!.ui(ambigTid, {
    action: 'navigate',
    section: 'welcome',
  })
  assert.equal(welcomeNavRes.ok, false)
  assert.match(String(welcomeNavRes.error ?? ''), /invalid section/)
  assert.doesNotMatch(String(welcomeNavRes.error ?? ''), /\bwelcome\b/)
  const workbenchNavRes = await session.engine.control!.ui(ambigTid, {
    action: 'navigate',
    section: 'workbench',
  })
  assert.equal(workbenchNavRes.ok, true)
  const navRes = await session.engine.control!.ui(ambigTid, {
    action: 'navigate',
    section: 'board',
    projectScope: '@superagent',
  })
  assert.equal(navRes.ok, true)
  const prefRes = await session.engine.control!.ui(ambigTid, {
    action: 'update_prefs',
    prefs: { darkMode: 'dark', monoFontSize: 15 },
  })
  assert.equal(prefRes.ok, true)

  wsA.close()
  wsB.close()
  await new Promise<void>((r) => server.close(() => r()))
  await hub.close()
})

test('C2 WS isolation: ui.action and hub.changed do not leak across users or to readonly_debug on shared clientSessionId', async () => {
  const { projDir, scratchRoot } = makeWorkspaceFixture()
  const session = new ToolCallingSession()
  const { hub, aliceToken, bobToken } = makeHub({ projDir, scratchRoot, session })
  const debugToken = hub.users.add('debug-observer', { scope: 'readonly_debug' })

  const api = createClientApi(hub.apiDeps)
  const server = createServer(api.clientApi)
  server.on('upgrade', api.clientWs)
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r))
  const port = (server.address() as AddressInfo).port

  const connectWs = async (token: string, clientSessionId: string) => {
    const events: Record<string, unknown>[] = []
    const ws = new WebSocket(
      `ws://127.0.0.1:${port}/api/v1/ws?token=${encodeURIComponent(token)}&clientSessionId=${encodeURIComponent(clientSessionId)}`,
    )
    await new Promise<void>((resolve, reject) => {
      ws.addEventListener('open', () => resolve())
      ws.addEventListener('error', (err) => reject(err))
    })
    ws.addEventListener('message', (ev) => {
      events.push(JSON.parse(String(ev.data)) as Record<string, unknown>)
    })
    return { ws, events }
  }

  const aliceWs = await connectWs(aliceToken, 'alice-win-1')
  const bobWs = await connectWs(bobToken, 'alice-win-1')
  const debugWs = await connectWs(debugToken, 'alice-win-1')

  // Alice triggers POST /api/v1/instruct (open_file on clientSessionId='alice-win-1').
  session.onRoute = async (cand, engine) => {
    if (cand.text.includes('open hub.ts')) {
      const res = await engine.control!.ui(cand.triggerId, {
        action: 'open_file',
        project: '@superagent',
        path: 'src/hub/hub.ts',
        startLine: 1,
        endLine: 10,
      })
      assert.equal(res.ok, true)
      assert.equal(res.delivered, 1)
      engine.reply(cand.threadId, 'Opened src/hub/hub.ts')
      return [{ triggerId: cand.triggerId, decision: 'direct', note: 'control_direct' }]
    }
    return [{ triggerId: cand.triggerId, decision: 'accept' }]
  }

  const instructRes = await fetch(`http://127.0.0.1:${port}/api/v1/instruct`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      text: 'open hub.ts in @superagent',
      requestId: 'req-iso-ui-1',
      clientSessionId: 'alice-win-1',
    }),
  })
  assert.equal(instructRes.status, 200)
  await hub.drain()

  // Alice triggers POST /api/v1/ask to create a ticket.
  const askRes = await fetch(`http://127.0.0.1:${port}/api/v1/ask`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      text: 'alice private task',
      requestId: 'req-iso-ask-1',
    }),
  })
  assert.equal(askRes.status, 200)
  await hub.drain()
  await new Promise((r) => setTimeout(r, 50))

  const aliceTicketId = hub.tickets()[0]?.id
  assert.ok(aliceTicketId)

  // Alice receives both ui.action(open_file) and hub.changed(ticketId).
  assert.ok(aliceWs.events.some((e) => e.event === 'ui.action' && e.kind === 'open_file'))
  assert.ok(aliceWs.events.some((e) => e.event === 'hub.changed' && e.ticketId === aliceTicketId))

  // Bob and readonly_debug connected with Alice's clientSessionId receive neither event.
  assert.equal(bobWs.events.filter((e) => e.event === 'ui.action').length, 0)
  assert.equal(
    bobWs.events.filter((e) => e.event === 'hub.changed' && e.ticketId === aliceTicketId).length,
    0,
  )
  assert.equal(debugWs.events.filter((e) => e.event === 'ui.action').length, 0)
  assert.equal(
    debugWs.events.filter((e) => e.event === 'hub.changed' && e.ticketId === aliceTicketId).length,
    0,
  )
  assert.equal(
    debugWs.events.filter((e) => e.event === 'hub.changed' && e.kind === 'conversation').length,
    0,
  )

  // Non-admin Bob can still receive his own ui.action when he triggers instruct on his own session,
  // while Alice (even as admin) and readonly_debug on the same clientSessionId do not receive Bob's ui.action.
  const bobSelfWs = await connectWs(bobToken, 'shared-win-2')
  const aliceSameSidWs = await connectWs(aliceToken, 'shared-win-2')
  const debugSameSidWs = await connectWs(debugToken, 'shared-win-2')

  const bobInstruct = await fetch(`http://127.0.0.1:${port}/api/v1/instruct`, {
    method: 'POST',
    headers: { authorization: `Bearer ${bobToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      text: 'open hub.ts for bob',
      requestId: 'req-iso-bob-ui-1',
      clientSessionId: 'shared-win-2',
    }),
  })
  assert.equal(bobInstruct.status, 200)
  await hub.drain()
  await new Promise((r) => setTimeout(r, 50))

  assert.equal(
    bobSelfWs.events.filter((e) => e.event === 'ui.action' && e.kind === 'open_file').length,
    1,
  )
  assert.equal(aliceSameSidWs.events.filter((e) => e.event === 'ui.action').length, 0)
  assert.equal(debugSameSidWs.events.filter((e) => e.event === 'ui.action').length, 0)

  aliceWs.ws.close()
  bobWs.ws.close()
  debugWs.ws.close()
  bobSelfWs.ws.close()
  aliceSameSidWs.ws.close()
  debugSameSidWs.ws.close()
  await new Promise<void>((r) => server.close(() => r()))
  await hub.close()
})

test('C2 sa_ui open_diff: multi-repo scoped WS delivery, admin external git repo, validation, and non-admin planRef authorization', async (t) => {
  const { projDir, scratchRoot } = makeWorkspaceFixture()
  const extRepoA = mkdtempSync(join(tmpdir(), 'sa-c2-diff-a-'))
  const extRepoB = mkdtempSync(join(tmpdir(), 'sa-c2-diff-b-'))
  const monorepo = mkdtempSync(join(tmpdir(), 'sa-c2-mono-'))
  const monorepoSub = join(monorepo, 'packages', 'allowed-pkg')
  const nonGitDir = mkdtempSync(join(tmpdir(), 'sa-c2-nongit-'))
  mkdirSync(monorepoSub, { recursive: true })
  t.after(() => {
    rmSync(extRepoA, { recursive: true, force: true })
    rmSync(extRepoB, { recursive: true, force: true })
    rmSync(monorepo, { recursive: true, force: true })
    rmSync(nonGitDir, { recursive: true, force: true })
  })
  const gitEnv = {
    ...process.env,
    GIT_AUTHOR_NAME: 'Test',
    GIT_AUTHOR_EMAIL: 'test@example.com',
    GIT_COMMITTER_NAME: 'Test',
    GIT_COMMITTER_EMAIL: 'test@example.com',
  }
  for (const dir of [extRepoA, extRepoB, monorepo]) {
    execFileSync('git', ['init', '-b', 'main'], { cwd: dir, stdio: 'pipe', env: gitEnv })
    writeFileSync(join(dir, 'README.md'), 'hi\n')
    execFileSync('git', ['add', '.'], { cwd: dir, stdio: 'pipe', env: gitEnv })
    execFileSync('git', ['commit', '-m', 'init'], { cwd: dir, stdio: 'pipe', env: gitEnv })
  }
  const realA = realpathSync(extRepoA)
  const realB = realpathSync(extRepoB)
  const realMonoSub = realpathSync(monorepoSub)

  const session = new ToolCallingSession()
  const { hub, aliceToken, bobToken } = makeHub({ projDir, scratchRoot, session })
  const api = createClientApi(hub.apiDeps)
  const server = createServer(api.clientApi)
  server.on('upgrade', api.clientWs)
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r))
  const port = (server.address() as AddressInfo).port
  const openSockets: WebSocket[] = []
  t.after(async () => {
    for (const ws of openSockets) ws.close()
    server.closeAllConnections?.()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
  })

  // Create a plan owned by Bob with a workspace target pointing at monorepoSub (not monorepo root)
  const bobPlanRes = await fetch(`http://127.0.0.1:${port}/api/v1/plans/create`, {
    method: 'POST',
    headers: { authorization: `Bearer ${bobToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      title: 'Bob Plan',
      slug: 'bob-plan',
      steps: [{ stepKey: 'S1', title: 'Diff' }],
    }),
  })
  assert.equal(bobPlanRes.status, 200)
  const bobPlanId = ((await bobPlanRes.json()) as { plan: { id: number } }).plan.id
  const saveTargetRes = await fetch(`http://127.0.0.1:${port}/api/v1/plans/targets/save`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      planId: bobPlanId,
      key: 'pkg',
      kind: 'workspace',
      path: monorepoSub,
    }),
  })
  assert.equal(saveTargetRes.status, 200)
  await saveTargetRes.text()

  const aliceWinA: Record<string, unknown>[] = []
  const aliceWinB: Record<string, unknown>[] = []
  const bobWin: Record<string, unknown>[] = []
  const connect = async (token: string, sid: string, sink: Record<string, unknown>[]) => {
    const ws = new WebSocket(
      `ws://127.0.0.1:${port}/api/v1/ws?token=${encodeURIComponent(token)}&clientSessionId=${sid}`,
    )
    await new Promise<void>((r) => ws.addEventListener('open', () => r()))
    ws.addEventListener('message', (ev) => {
      const m = JSON.parse(String(ev.data)) as Record<string, unknown>
      if (m.event === 'ui.action') sink.push(m)
    })
    return ws
  }
  const wsA = await connect(aliceToken, 'diff-win-A', aliceWinA)
  const wsB = await connect(aliceToken, 'diff-win-B', aliceWinB)
  const wsBob = await connect(bobToken, 'diff-win-Bob', bobWin)
  openSockets.push(wsA, wsB, wsBob)

  // 1. Admin opens multi-repo external git repos with planRef + verifies validation errors
  let nonGitErr: Record<string, unknown> | undefined
  let badRefErr: Record<string, unknown> | undefined
  let adminOpenRes: Record<string, unknown> | undefined
  session.onRoute = async (cand, engine) => {
    if (cand.text.includes('admin-open-diff')) {
      nonGitErr = await engine.control!.ui(cand.triggerId, {
        action: 'open_diff',
        targets: [{ repoPath: nonGitDir, scope: 'working' }],
      })
      badRefErr = await engine.control!.ui(cand.triggerId, {
        action: 'open_diff',
        targets: [
          { repoPath: extRepoA, scope: 'compare', sourceRef: 'bad..ref', targetRef: 'main' },
        ],
      })
      adminOpenRes = await engine.control!.ui(cand.triggerId, {
        action: 'open_diff',
        planRef: String(bobPlanId),
        targets: [
          {
            label: 'A',
            repoPath: extRepoA,
            scope: 'compare',
            sourceRef: 'feat/a',
            targetRef: 'main',
          },
          {
            label: 'B',
            repoPath: extRepoB,
            scope: 'compare',
            sourceRef: 'feat/b',
            targetRef: 'main',
          },
        ],
      })
      engine.reply(cand.threadId, 'Opened diffs')
      return [{ triggerId: cand.triggerId, decision: 'direct', note: 'control_direct' }]
    }
    if (cand.text.includes('bob-open-diff')) {
      const denied = await engine.control!.ui(cand.triggerId, {
        action: 'open_diff',
        targets: [{ repoPath: extRepoA, scope: 'working' }],
      })
      assert.equal(denied.ok, false)

      const allowed = await engine.control!.ui(cand.triggerId, {
        action: 'open_diff',
        planRef: String(bobPlanId),
        targets: [{ repoPath: monorepoSub, scope: 'working' }],
      })
      assert.equal(allowed.ok, true)
      // Must NOT expand monorepoSub up to monorepo root for non-admin
      assert.equal((allowed.targets as { repoPath: string }[])[0].repoPath, realMonoSub)
      engine.reply(cand.threadId, 'Opened Bob pkg diff')
      return [{ triggerId: cand.triggerId, decision: 'direct', note: 'control_direct' }]
    }
    return [{ triggerId: cand.triggerId, decision: 'accept' }]
  }

  const adminInstructRes = await fetch(`http://127.0.0.1:${port}/api/v1/instruct`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      text: 'admin-open-diff',
      requestId: 'req-admin-diff-1',
      clientSessionId: 'diff-win-A',
    }),
  })
  await adminInstructRes.text()
  const bobInstructRes = await fetch(`http://127.0.0.1:${port}/api/v1/instruct`, {
    method: 'POST',
    headers: { authorization: `Bearer ${bobToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      text: 'bob-open-diff',
      requestId: 'req-bob-diff-1',
      clientSessionId: 'diff-win-Bob',
    }),
  })
  await bobInstructRes.text()
  await hub.drain()
  await new Promise((r) => setTimeout(r, 50))

  assert.equal(nonGitErr?.ok, false)
  assert.equal(badRefErr?.ok, false)
  assert.equal(adminOpenRes?.ok, true)
  assert.equal(adminOpenRes?.delivered, 1)
  assert.deepEqual(
    (adminOpenRes?.targets as { repoPath: string }[] | undefined)?.map((x) => x.repoPath),
    [realA, realB],
  )
  assert.equal(aliceWinA.length, 1)
  assert.equal(aliceWinB.length, 0)
  assert.equal(aliceWinA[0].kind, 'open_diff')
  const payloadA = aliceWinA[0].payload as { targets: unknown[]; planId?: number }
  assert.equal(payloadA.targets.length, 2)
  assert.equal(payloadA.planId, bobPlanId)

  assert.equal(bobWin.length, 1)
  const payloadBob = bobWin[0].payload as { targets: { repoPath: string }[]; planId?: number }
  assert.equal(payloadBob.planId, bobPlanId)
  assert.equal(payloadBob.targets[0].repoPath, realMonoSub)
})

test('C2 sa_ui open_preview: loopback guardrail, project previewUrl fallback, scoped WS push, and uiLink chip', async (t) => {
  const { projDir, scratchRoot } = makeWorkspaceFixture()
  const session = new ToolCallingSession()
  const { hub, aliceToken } = makeHub({ projDir, scratchRoot, session })
  const api = createClientApi(hub.apiDeps)
  const server = createServer(api.clientApi)
  server.on('upgrade', api.clientWs)
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r))
  const port = (server.address() as AddressInfo).port
  const openSockets: WebSocket[] = []
  t.after(async () => {
    for (const ws of openSockets) ws.close()
    server.closeAllConnections?.()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
  })

  // Save previewCommand and previewUrl via /api/v1/projects/save
  const saveProjRes = await fetch(`http://127.0.0.1:${port}/api/v1/projects/save`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      projects: [
        {
          name: 'app',
          kind: 'local',
          path: projDir,
          previewCommand: 'npm run dev',
          previewUrl: 'http://localhost:3000/checkout',
        },
      ],
    }),
  })
  assert.equal(saveProjRes.status, 200)
  const savedProjBody = (await saveProjRes.json()) as {
    projects: { name: string; previewCommand?: string; previewUrl?: string }[]
  }
  assert.equal(savedProjBody.projects[0].previewCommand, 'npm run dev')
  assert.equal(savedProjBody.projects[0].previewUrl, 'http://localhost:3000/checkout')

  const winA: { kind: string; label?: string; payload: Record<string, unknown> }[] = []
  const winB: { kind: string; label?: string; payload: Record<string, unknown> }[] = []
  const connectSession = async (
    sid: string,
    bucket: { kind: string; label?: string; payload: Record<string, unknown> }[],
  ) => {
    const ws = new WebSocket(
      `ws://127.0.0.1:${port}/api/v1/ws?token=${encodeURIComponent(aliceToken)}&clientSessionId=${encodeURIComponent(sid)}`,
    )
    openSockets.push(ws)
    await new Promise<void>((resolve, reject) => {
      ws.addEventListener('open', () => resolve(), { once: true })
      ws.addEventListener('error', (err) => reject(err), { once: true })
    })
    ws.addEventListener('message', (ev) => {
      const msg = JSON.parse(String(ev.data)) as {
        event?: string
        kind?: string
        label?: string
        payload?: Record<string, unknown>
      }
      if (msg.event === 'ui.action' && msg.kind && msg.payload) {
        bucket.push({ kind: msg.kind, label: msg.label, payload: msg.payload })
      }
    })
  }
  await connectSession('preview-win-A', winA)
  await connectSession('preview-win-B', winB)

  let externalErr: Record<string, unknown> | undefined
  let ipv6Res: Record<string, unknown> | undefined
  let projectFallbackRes: Record<string, unknown> | undefined

  session.onRoute = async (cand, engine) => {
    const control = engine.control!
    externalErr = await control.ui(cand.triggerId, {
      action: 'open_preview',
      url: 'https://example.com/phish',
    })
    ipv6Res = await control.ui(cand.triggerId, {
      action: 'open_preview',
      url: 'http://[::1]:5173/',
    })
    projectFallbackRes = await control.ui(cand.triggerId, {
      action: 'open_preview',
      project: 'app',
    })
    engine.reply(cand.threadId, 'Preview is ready.')
    return [{ triggerId: cand.triggerId, decision: 'direct', note: 'control_direct' }]
  }

  const res = await fetch(`http://127.0.0.1:${port}/api/v1/instruct`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      text: 'open preview',
      requestId: 'req-preview-1',
      clientSessionId: 'preview-win-A',
    }),
  })
  await res.text()
  await hub.drain()
  await new Promise((r) => setTimeout(r, 50))

  assert.equal(externalErr?.ok, false)
  assert.match(String(externalErr?.error), /loopback/)
  assert.equal(ipv6Res?.ok, true)
  assert.equal(ipv6Res?.delivered, 1)
  assert.equal(projectFallbackRes?.ok, true)
  assert.equal(projectFallbackRes?.delivered, 1)
  assert.equal(projectFallbackRes?.url, 'http://localhost:3000/checkout')
  assert.equal(projectFallbackRes?.project, 'app')

  assert.equal(winA.length, 2)
  assert.equal(winB.length, 0)
  assert.equal(winA[1].kind, 'open_preview')
  assert.equal(winA[1].label, 'Open Preview · localhost:3000')
  assert.equal(winA[1].payload.url, 'http://localhost:3000/checkout')

  const convRes = await fetch(`http://127.0.0.1:${port}/api/v1/conversation`, {
    headers: { authorization: `Bearer ${aliceToken}` },
  })
  const convBody = (await convRes.json()) as {
    items?: {
      speaker?: string
      text?: string
      uiLinks?: { kind: string; label: string; payload: Record<string, unknown> }[]
    }[]
  }
  const replyMsg = (convBody.items ?? []).find(
    (m) => m.speaker === 'router' && m.text?.includes('Preview is ready.'),
  )
  assert.ok(
    replyMsg?.uiLinks?.some(
      (l) => l.kind === 'open_preview' && l.payload.url === 'http://localhost:3000/checkout',
    ),
  )
})
