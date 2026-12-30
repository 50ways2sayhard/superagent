import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { openHub } from '../../src/hub/hub.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type { RouteDecision, SessionEngine } from '../../src/hub/session/types.ts'
import {
  DEFAULT_SETTINGS,
  type ProjectConfig,
  type RoleConfig,
  type Settings,
} from '../../src/config/defaults.ts'
import {
  extractProjectMentions,
  findProjectByRef,
  gitRepoSlug,
  projectSummaryLine,
  resolveProject,
  validateProjects,
} from '../../src/hub/shared/projects.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import {
  defaultClientSources,
  FakeGitHub,
  ScriptedAgent,
  issueComment,
  tempDbPath,
} from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

class ToolCallingMainSession implements MainSession {
  engine!: SessionEngine
  seen: Candidate[] = []
  plan: (c: Candidate) => RouteDecision[] = (c) => [{ triggerId: c.triggerId, decision: 'accept' }]
  bind(e: SessionEngine) {
    this.engine = e
  }
  async route(candidates: Candidate[]): Promise<Route[]> {
    this.seen.push(...candidates)
    for (const c of candidates) this.engine.route(this.plan(c))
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

class InlineRoleSessions implements RoleSessions {
  engine!: RoleEngine
  contexts: ReturnType<RoleEngine['ticketContext']>[] = []
  bind(e: RoleEngine) {
    this.engine = e
  }
  async send(card: RoleCard): Promise<void> {
    if (card.kind === 'dispatch') {
      const ctx = this.engine.ticketContext(card.ticketId)
      this.contexts.push(ctx)
      if (!('error' in ctx)) {
        this.engine.spawn(card.ticketId, card.role, { prompt: `Handle ${card.ticketId}` })
      }
    } else if (card.kind === 'worker_report') {
      const rep = this.engine.readReport(card.reportId)
      if (!('error' in rep)) {
        this.engine.report(card.ticketId, card.role, {
          status: rep.status as 'ready' | 'failed',
          summary: rep.summary,
        })
      }
    }
  }
}

const PROFILES: ProfileInfo[] = [
  {
    id: 'w-coder',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    capabilities: ['tools:write'],
  },
  {
    id: 'w-res',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    capabilities: ['tools:write'],
  },
]

const ROLES: RoleConfig[] = [
  {
    name: 'coder',
    prompt: 'You are coder.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
    workers: ['w-coder'],
    collaboration: 'solo',
  },
  {
    name: 'researcher',
    prompt: 'You are researcher.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-sonnet-5-5' },
    workers: ['w-res'],
    collaboration: 'solo',
  },
]

const SETTINGS: Settings = {
  ...DEFAULT_SETTINGS,
  defaultRole: 'researcher',
}

const guiInstruct = (requestId: string, text: string): GuiEvent => ({
  source: 'gui',
  kind: 'instruct',
  requestId,
  login: 'alice',
  text,
})

test('validateProjects checks fields, git injection guards, and ownerRole', () => {
  const valid = validateProjects(
    [
      {
        name: 'app',
        kind: 'local',
        path: ' ~/proj/app ',
        ownerRole: 'coder',
        description: 'Main app',
      },
      {
        name: 'web',
        kind: 'git',
        gitUrl: 'https://github.com/acme/web.git',
        branch: 'main',
        ownerRole: 'researcher',
      },
    ],
    ROLES,
  )
  assert.match(valid[0].id ?? '', /^prj_[0-9a-f]{12}$/)
  assert.match(valid[1].id ?? '', /^prj_[0-9a-f]{12}$/)
  assert.deepEqual(
    valid.map(({ id: _id, ...rest }) => rest),
    [
      {
        name: 'app',
        kind: 'local',
        path: '~/proj/app',
        ownerRole: 'coder',
        description: 'Main app',
      },
      {
        name: 'web',
        kind: 'git',
        gitUrl: 'https://github.com/acme/web.git',
        branch: 'main',
        ownerRole: 'researcher',
      },
    ],
  )

  assert.throws(() => validateProjects([{ name: '', kind: 'local', path: '/tmp' }]), /needs a name/)
  assert.throws(
    () => validateProjects([{ name: 'bad name', kind: 'local', path: '/tmp' }]),
    /whitespace or @/,
  )
  assert.throws(
    () => validateProjects([{ name: 'bad@name', kind: 'local', path: '/tmp' }]),
    /whitespace or @/,
  )
  assert.throws(
    () =>
      validateProjects([
        { name: 'dup', kind: 'local', path: '/a' },
        { name: 'dup', kind: 'local', path: '/b' },
      ]),
    /duplicate project dup/,
  )
  assert.throws(
    () => validateProjects([{ name: 'x', kind: 'svn' as any, path: '/a' }]),
    /kind must be local or git/,
  )
  assert.throws(() => validateProjects([{ name: 'x', kind: 'local' }]), /local project needs path/)
  assert.throws(() => validateProjects([{ name: 'x', kind: 'git' }]), /git project needs gitUrl/)
  assert.throws(
    () => validateProjects([{ name: 'x', kind: 'git', gitUrl: '--upload-pack=evil' }]),
    /must not start with -/,
  )
  assert.throws(
    () => validateProjects([{ name: 'x', kind: 'git', gitUrl: 'https://x/y.git', branch: '-b' }]),
    /must not start with -/,
  )
  assert.throws(
    () => validateProjects([{ name: 'x', kind: 'local', path: '/tmp', ownerRole: 'ghost' }], ROLES),
    /unknown owner role ghost/,
  )
})

test('extractProjectMentions, gitRepoSlug, and resolveProject handle boundaries, Chinese suffixes, and priority', () => {
  const projects: ProjectConfig[] = [
    { name: 'app', kind: 'local', path: '/tmp/app', ownerRole: 'coder' },
    {
      name: 'app-web',
      kind: 'git',
      gitUrl: 'https://github.com/acme/app-web.git',
      ownerRole: 'researcher',
    },
    { name: '前端项目', kind: 'local', path: '/tmp/fe', ownerRole: 'coder' },
  ]

  assert.deepEqual(
    extractProjectMentions(
      '请看 @app-web 的构建，顺便检查 @app的接口 和 @前端项目的登录页',
      projects,
    ).map((p) => p.name),
    ['app-web', 'app', '前端项目'],
  )
  assert.deepEqual(
    extractProjectMentions('联系 alice@app.com 或者 user@app 和 @apple', projects),
    [],
  )
  assert.deepEqual(
    extractProjectMentions('@app，修复一下；然后再看下 @app', projects).map((p) => p.name),
    ['app'],
  )

  assert.equal(gitRepoSlug('https://github.com/acme/app-web.git/'), 'acme/app-web')
  assert.equal(gitRepoSlug('git@github.com:acme/app-web.git'), 'acme/app-web')
  assert.equal(gitRepoSlug('https://gitlab.com/org/sub/repo.git'), 'org/sub/repo')
  assert.equal(gitRepoSlug('https://git.internal/myrepo.git'), 'myrepo')

  assert.equal(
    resolveProject(projects, {
      text: 'look at @前端项目',
      hintedProject: 'app',
      scope: 'acme/app-web',
    })?.name,
    '前端项目',
  )
  assert.equal(
    resolveProject(projects, { text: 'fix build', hintedProject: 'app', scope: 'acme/app-web' })
      ?.name,
    'app',
  )
  assert.equal(
    resolveProject(projects, { text: 'fix build', scope: 'acme/app-web' })?.name,
    'app-web',
  )
})

test('@project mention prioritizes project.ownerRole over Router role and defaultRole, and populates RoleTicketContext', async () => {
  const localDir = tempDir('sa-proj-local-')
  const projects: ProjectConfig[] = [
    {
      name: 'backend',
      kind: 'local',
      path: localDir,
      ownerRole: 'coder',
      description: 'Core API server',
    },
  ]
  const session = new ToolCallingMainSession()
  // Router proposes a generic role (`researcher`), but @backend has ownerRole `coder`.
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'accept', role: 'researcher' }]
  const roleSessions = new InlineRoleSessions()
  const agent = new ScriptedAgent(() => [
    { type: 'text', text: 'working' },
    { type: 'report', status: 'ready', summary: 'Checked backend API' },
    { type: 'turn_end' },
  ])
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-res': agent },
      profiles: PROFILES,
      workRoot: tempDbPath() + '.work',
    }),
    settings: SETTINGS,
    roles: ROLES,
    projects,
  })

  hub.receive(guiInstruct('p-1', '@backend 请排查接口超时'))
  await hub.drain()

  const tickets = hub.tickets()
  assert.equal(tickets.length, 1)
  assert.equal(tickets[0].project, 'backend')
  assert.equal(tickets[0].scope, 'backend')
  assert.equal(tickets[0].role, 'coder')
  assert.equal(agent.starts.length, 1)
  assert.equal(agent.starts[0].dir, resolve(localDir))
  assert.match(
    agent.starts[0].prompt,
    new RegExp(projectSummaryLine(projects[0]).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
  )

  const roleCtx = roleSessions.contexts[0]
  assert.ok(roleCtx && !('error' in roleCtx))
  if (roleCtx && !('error' in roleCtx)) {
    assert.equal(roleCtx.project?.name, 'backend')
    assert.equal(roleCtx.project?.ownerRole, 'coder')
    assert.equal(roleCtx.project?.location, localDir)
  }

  await hub.close()
})

test('natural conversation without @ exposes projects in evalContext, rejects unknown project, and routes via Router project hint', async () => {
  const localDir = tempDir('sa-proj-natural-')
  const projects: ProjectConfig[] = [
    {
      name: 'payments',
      kind: 'local',
      path: localDir,
      ownerRole: 'coder',
      description: 'Billing and Stripe webhooks',
    },
  ]
  const session = new ToolCallingMainSession()
  const agent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'Checked billing' },
  ])
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: session,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-res': agent },
      profiles: PROFILES,
      workRoot: tempDbPath() + '.work',
    }),
    settings: SETTINGS,
    roles: ROLES,
    projects,
  })

  hub.receive(issueComment({ body: '@superagent Stripe webhook signature fails on @payments' }))
  await hub.drain({ untilRunning: true })
  const firstTrigger = session.seen[0].triggerId
  const evalCtx = session.engine.evalContext(firstTrigger)
  assert.ok(!('error' in evalCtx))
  if (!('error' in evalCtx)) {
    assert.deepEqual(evalCtx.mentionedProjects, ['payments'])
    assert.deepEqual(evalCtx.projects, [
      {
        name: 'payments',
        kind: 'local',
        location: localDir,
        ownerRole: 'coder',
        description: 'Billing and Stripe webhooks',
      },
    ])
  }
  await hub.drain()

  // Natural mention without `@`: Router returns `project: 'payments'`.
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'accept', project: 'payments' }]
  hub.receive(guiInstruct('p-nat-1', 'Stripe webhook signature fails'))
  await hub.drain()

  const naturalTicket = hub.tickets().find((t) => t.id !== hub.tickets()[0].id)!
  assert.equal(naturalTicket.project, 'payments')
  assert.equal(naturalTicket.role, 'coder')
  assert.equal(agent.starts.at(-1)?.dir, resolve(localDir))

  // Unknown project on route() is rejected cleanly.
  hub.receive(guiInstruct('p-bad-1', 'something else'))
  const queued = session.engine.route([
    { triggerId: 'gui:instruct:p-bad-1', decision: 'accept', project: 'missing-proj' },
  ])
  assert.deepEqual(queued.rejected, [{ triggerId: 'gui:instruct:p-bad-1', why: 'unknown project' }])
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'ignore', note: 'cleanup' }]
  await hub.drain()

  await hub.close()
})

test('Runner clones git project branch once, reuses workspace on follow-up, and reports error for missing local dir or leading-dash git args', async () => {
  // Prepare an offline bare git repo with branch `feat/demo`.
  const root = tempDir('sa-git-proj-')
  const bareRepo = join(root, 'remote.git')
  const seedDir = join(root, 'seed')
  execFileSync('git', ['init', '--bare', bareRepo])
  execFileSync('git', ['clone', bareRepo, seedDir])
  execFileSync('git', ['-C', seedDir, 'checkout', '-b', 'feat/demo'])
  writeFileSync(join(seedDir, 'README.md'), 'hello from feat/demo\n')
  execFileSync('git', ['-C', seedDir, 'add', 'README.md'])
  execFileSync('git', [
    '-C',
    seedDir,
    '-c',
    'user.name=test',
    '-c',
    'user.email=test@example.com',
    'commit',
    '-m',
    'init',
  ])
  execFileSync('git', ['-C', seedDir, 'push', '-u', 'origin', 'feat/demo'])

  const workRoot = join(root, 'work')
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [{ type: 'report', status: 'ready', summary: 'Follow-up complete' }]
      : [{ type: 'report', status: 'waiting', summary: 'Need confirmation' }],
  )
  const runner = new Runner({ agent, workRoot })
  const events: { type: string; payload: any }[] = []
  runner.attach({
    started: (id, ref) => events.push({ type: 'started', payload: { id, ref } }),
    accepted: (id) => events.push({ type: 'accepted', payload: { id } }),
    report: (id, r) => events.push({ type: 'report', payload: { id, r } }),
    ended: (id, outcome) => events.push({ type: 'ended', payload: { id, outcome } }),
  })

  runner.launch({
    assignmentId: 'A-git-1',
    ticketId: 'T-git-1',
    shortName: 't-git-1',
    prompt: 'Inspect repo',
    context: [],
    workspace: { kind: 'git', name: 'demo', gitUrl: `file://${bareRepo}`, branch: 'feat/demo' },
  })
  await runner.idle()

  const clonedDir = agent.starts[0].dir
  assert.equal(clonedDir, join(workRoot, 'worktrees', 'demo', 't-git-1'))
  assert.equal(readFileSync(join(clonedDir, 'README.md'), 'utf8'), 'hello from feat/demo\n')
  assert.equal(
    execFileSync('git', ['-C', clonedDir, 'rev-parse', '--abbrev-ref', 'HEAD'], {
      encoding: 'utf8',
    }).trim(),
    'superagent/t-git-1',
  )

  // Remove the bare remote so any attempt to re-clone would fail; follow-up must reuse clonedDir.
  rmSync(bareRepo, { recursive: true, force: true })
  runner.launch({
    assignmentId: 'A-git-2',
    ticketId: 'T-git-1',
    shortName: 't-git-1',
    prompt: 'Continue',
    context: [],
    resumeRef: 'sess-1',
    workspace: { kind: 'git', name: 'demo', gitUrl: `file://${bareRepo}`, branch: 'feat/demo' },
  })
  await runner.idle()
  assert.equal(agent.starts[1].dir, clonedDir)
  const followUpOutcome = events.at(-1)?.payload.outcome as { reason: string } | undefined
  assert.ok(followUpOutcome)
  assert.equal(followUpOutcome.reason, 'turn_end')

  // Missing local directory fails cleanly with an error outcome.
  const missingDir = join(root, 'does-not-exist')
  assert.equal(existsSync(missingDir), false)
  runner.launch({
    assignmentId: 'A-local-miss',
    ticketId: 'T-local-miss',
    shortName: 't-local-miss',
    prompt: 'Check',
    context: [],
    workspace: { kind: 'local', name: 'missing', path: missingDir },
  })
  await runner.idle()
  const missOutcome = events.at(-1)?.payload.outcome as { reason: string; message?: string }
  assert.equal(missOutcome.reason, 'error')
  assert.match(missOutcome.message ?? '', /local directory not found/)

  // File path passed as local project directory fails clearly.
  const notADir = join(root, 'plain-file.txt')
  writeFileSync(notADir, 'not a dir')
  runner.launch({
    assignmentId: 'A-local-file',
    ticketId: 'T-local-file',
    shortName: 't-local-file',
    prompt: 'Check',
    context: [],
    workspace: { kind: 'local', name: 'not-dir', path: notADir },
  })
  await runner.idle()
  const fileOutcome = events.at(-1)?.payload.outcome as { reason: string; message?: string }
  assert.equal(fileOutcome.reason, 'error')
  assert.match(fileOutcome.message ?? '', /local path is not a directory/)

  // Leading-dash gitUrl fails cleanly without invoking git clone flags.
  runner.launch({
    assignmentId: 'A-git-bad',
    ticketId: 'T-git-bad',
    shortName: 't-git-bad',
    prompt: 'Check',
    context: [],
    workspace: { kind: 'git', name: 'bad', gitUrl: '--upload-pack=touch-pwn' },
  })
  await runner.idle()
  const badOutcome = events.at(-1)?.payload.outcome as { reason: string; message?: string }
  assert.equal(badOutcome.reason, 'error')
  assert.match(badOutcome.message ?? '', /invalid git clone arguments/)

  await runner.close()
})

test('validateProjects assigns stable prj_ ids, enforces uniqueness/format, and resolveProject matches projectId', () => {
  const validated = validateProjects([
    { name: 'alpha', kind: 'local', path: '/tmp/alpha' },
    { id: 'prj_custom001122', name: 'beta', kind: 'local', path: '/tmp/beta' },
  ])
  assert.match(validated[0].id ?? '', /^prj_[0-9a-f]{12}$/)
  assert.equal(validated[1].id, 'prj_custom001122')
  assert.notEqual(validated[0].id, validated[1].id)

  assert.throws(
    () =>
      validateProjects([
        { id: 'prj_dup', name: 'a', kind: 'local', path: '/tmp/a' },
        { id: 'prj_dup', name: 'b', kind: 'local', path: '/tmp/b' },
      ]),
    /duplicate project id/,
  )
  assert.throws(
    () => validateProjects([{ id: 'bad id', name: 'a', kind: 'local', path: '/tmp/a' }]),
    /id must not contain whitespace or @/,
  )
  assert.throws(
    () => validateProjects([{ id: 'bad@id', name: 'a', kind: 'local', path: '/tmp/a' }]),
    /id must not contain whitespace or @/,
  )

  assert.equal(findProjectByRef(validated, { id: 'prj_custom001122', name: 'stale' })?.name, 'beta')
  assert.equal(findProjectByRef(validated, { name: 'alpha' })?.id, validated[0].id)
  assert.equal(resolveProject(validated, { projectId: validated[0].id })?.name, 'alpha')
  assert.equal(resolveProject(validated, { hintedProject: 'prj_custom001122' })?.name, 'beta')
  assert.equal(resolveProject(validated, { hintedProject: 'alpha' })?.id, validated[0].id)

  // isolation and baseBranch validation
  const withIso = validateProjects([
    {
      name: 'iso',
      kind: 'local',
      path: '/tmp/iso',
      isolation: 'worktree',
      baseBranch: 'main',
    },
  ])
  assert.equal(withIso[0].isolation, 'worktree')
  assert.equal(withIso[0].baseBranch, 'main')
  assert.throws(
    () =>
      validateProjects([
        { name: 'bad-iso', kind: 'local', path: '/tmp/x', isolation: 'invalid' as 'worktree' },
      ]),
    /isolation must be worktree or direct/,
  )
  assert.throws(
    () =>
      validateProjects([{ name: 'bad-base', kind: 'local', path: '/tmp/x', baseBranch: '--evil' }]),
    /baseBranch must not start with -/,
  )

  // previewCommand and previewUrl validation
  const withPreview = validateProjects([
    {
      name: 'web-app',
      kind: 'local',
      path: '/tmp/web-app',
      previewCommand: '  npm run dev  ',
      previewUrl: '  http://localhost:3000/checkout  ',
    },
  ])
  assert.equal(withPreview[0].previewCommand, 'npm run dev')
  assert.equal(withPreview[0].previewUrl, 'http://localhost:3000/checkout')

  assert.throws(
    () =>
      validateProjects([
        { name: 'bad-preview', kind: 'local', path: '/tmp/x', previewUrl: 'not-a-url' },
      ]),
    /previewUrl must be a valid http\(s\) URL/,
  )
  assert.throws(
    () =>
      validateProjects([
        { name: 'bad-scheme', kind: 'local', path: '/tmp/x', previewUrl: 'file:///etc/passwd' },
      ]),
    /previewUrl must use http or https/,
  )
})
