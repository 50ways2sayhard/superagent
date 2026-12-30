import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdirSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { DatabaseSync } from 'node:sqlite'
import { openHub } from '../../src/hub/hub.ts'
import { readConversation } from '../../src/hub/store/conversation.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import { buildReadableShortName, summarizeTicketTitle } from '../../src/hub/engine/eval.ts'
import {
  extractFileMentions,
  extractPlanMentions,
  extractRoleMentions,
  stripSkillAppendix,
} from '../../src/hub/shared/mentions.ts'
import { extractProjectMentions, resolveProject } from '../../src/hub/shared/projects.ts'
import { resolveEventFiles } from '../../src/api/routes/types.ts'
import { formatAttachedFileContext, resolveAttachedFiles } from '../../src/hub/shared/files.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type { EvalContext, RouteDecision, SessionEngine } from '../../src/hub/session/types.ts'
import {
  DEFAULT_SETTINGS,
  type ProjectConfig,
  type RoleConfig,
  type Settings,
} from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { defaultClientSources, ScriptedAgent, tempDbPath } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

class RecordingMainSession implements MainSession {
  engine!: SessionEngine
  seen: Candidate[] = []
  evalContexts: EvalContext[] = []
  plan: (c: Candidate) => RouteDecision[] = (c) => [{ triggerId: c.triggerId, decision: 'accept' }]

  bind(e: SessionEngine) {
    this.engine = e
  }

  async route(candidates: Candidate[]): Promise<Route[]> {
    this.seen.push(...candidates)
    for (const c of candidates) {
      const ctx = this.engine.evalContext(c.triggerId)
      if (ctx && !('error' in ctx)) this.evalContexts.push(ctx)
      this.engine.route(this.plan(c))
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

class RecordingRoleSessions implements RoleSessions {
  engine!: RoleEngine
  contexts: ReturnType<RoleEngine['ticketContext']>[] = []
  cards: RoleCard[] = []

  bind(e: RoleEngine) {
    this.engine = e
  }

  async send(card: RoleCard): Promise<void> {
    this.cards.push(card)
    if (card.kind === 'dispatch') {
      const ctx = this.engine.ticketContext(card.ticketId)
      this.contexts.push(ctx)
      if (!('error' in ctx)) {
        this.engine.spawn(card.ticketId, card.role, { prompt: `Handle ${card.ticketId}` })
      }
    } else if (card.kind === 'followup') {
      const ctx = this.engine.ticketContext(card.ticketId)
      if (!('error' in ctx)) {
        const last = [...ctx.assignments].reverse().find((a) => a.kind === 'work' && a.accepted)
        if (last) {
          this.engine.steer(card.ticketId, card.role, {
            assignmentId: last.id,
            text: 'Continue with follow-up',
          })
        }
      }
    } else if (card.kind === 'worker_report') {
      const rep = this.engine.readReport(card.reportId)
      if (!('error' in rep)) {
        this.engine.report(card.ticketId, card.role, {
          status: rep.status as 'ready' | 'waiting' | 'failed',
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
    id: 'w-rev',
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
    name: 'reviewer',
    prompt: 'You are reviewer.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-sonnet-5-5' },
    workers: ['w-rev'],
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

test('extractRoleMentions, extractFileMentions, and extractProjectMentions parse tokens cleanly without cross-triggering', () => {
  const projects: ProjectConfig[] = [
    { name: 'app', kind: 'local', path: '/tmp/app', ownerRole: 'coder' },
    { name: 'coder', kind: 'local', path: '/tmp/coder-repo', ownerRole: 'researcher' },
  ]

  // `@role:<name>`, `@<name>`, CJK boundaries, and case-insensitive matching.
  const roleHits = extractRoleMentions(
    '请让@Reviewer 看下这个问题，或者让 @role:coder_helper 与 @role:coder 跟进，联系 alice@reviewer.com 忽略',
    [...ROLES, { ...ROLES[1], name: 'coder_helper' }],
  )
  assert.deepEqual(
    roleHits.map((r) => r.name),
    ['reviewer', 'coder_helper', 'coder'],
  )

  // File tokens never trigger role or project mentions from inside paths.
  const mixedText =
    '@role:coder 看下 @file:src/reviewer/app.ts @./docs/coder.md @file:"my notes/spec v1.md"，@~/a.txt, @/tmp/b.log)'
  assert.deepEqual(
    extractRoleMentions(mixedText, ROLES).map((r) => r.name),
    ['coder'],
  )
  assert.deepEqual(extractProjectMentions(mixedText, projects), [])
  assert.deepEqual(extractFileMentions(mixedText), [
    'src/reviewer/app.ts',
    './docs/coder.md',
    'my notes/spec v1.md',
    '~/a.txt',
    '/tmp/b.log',
  ])

  // Duplicate file paths are deduplicated preserving first appearance order.
  assert.deepEqual(
    extractFileMentions('@file:src/a.ts 然后再看 @file:src/b.ts 和 @file:src/a.ts'),
    ['src/a.ts', 'src/b.ts'],
  )
})

test('stripSkillAppendix prevents SKILL.md example mentions from hijacking routing, file attachments, or ticket titles', async () => {
  const root = tempDir('sa-skill-appendix-')
  const projDir = join(root, 'app')
  const outsideDir = join(root, 'outside')
  mkdirSync(join(projDir, 'src'), { recursive: true })
  mkdirSync(outsideDir, { recursive: true })
  writeFileSync(join(projDir, 'src', 'auth.ts'), 'export const auth = true;\n')
  const hostSecretPath = join(outsideDir, 'secret.env')
  writeFileSync(hostSecretPath, 'API_KEY=secret\n')

  const projects: ProjectConfig[] = [
    { id: 'p-app', name: 'app', kind: 'local', path: projDir, ownerRole: 'coder' },
    { id: 'p-other', name: 'other-proj', kind: 'local', path: outsideDir, ownerRole: 'reviewer' },
  ]
  const plans = [
    { id: 1, slug: 'user-plan' },
    { id: 2, slug: 'example-plan' },
  ]

  const skillBody = [
    'Review every changed file carefully.',
    'Examples:',
    '- Attach files with @file:src/other.ts or @./README.md or @~/notes.txt or @' + hostSecretPath,
    '- Target another project with @other-proj and role @role:reviewer and @plan:example-plan',
  ].join('\n')

  // Case 1: User omits @project/@role/@plan/@file; example tokens inside SKILL.md must be ignored.
  const expandedNoUserMentions = `fix auth\n\n---\n[Skill: code-review]\n${skillBody}`
  assert.equal(stripSkillAppendix(expandedNoUserMentions), 'fix auth')
  assert.equal(
    stripSkillAppendix(`fix auth\r\n\r\n---\r\n[Skill: code-review]\r\n${skillBody}`),
    'fix auth',
  )
  assert.deepEqual(extractFileMentions(expandedNoUserMentions), [])
  assert.deepEqual(extractProjectMentions(expandedNoUserMentions, projects), [])
  assert.deepEqual(extractRoleMentions(expandedNoUserMentions, ROLES), [])
  assert.deepEqual(extractPlanMentions(expandedNoUserMentions, plans), [])
  assert.equal(resolveProject(projects, { text: expandedNoUserMentions }), undefined)

  // Ticket shortName & title ignore the appended SKILL.md block.
  const nowMs = Date.UTC(2026, 11, 29, 12, 0, 0)
  assert.equal(
    buildReadableShortName(expandedNoUserMentions, 'T-1', nowMs, () => false),
    '2026-12-29-fix-auth',
  )
  assert.equal(summarizeTicketTitle(expandedNoUserMentions, 'fix-auth', 'T-1'), 'fix auth')
  // Mention-only header must not fall through into `---` or `[Skill: ...]` lines.
  const mentionOnlyHeader = `@app\n\n---\n[Skill: code-review]\n${skillBody}`
  assert.equal(summarizeTicketTitle(mentionOnlyHeader, 'T-2', 'T-2'), 'T-2')

  // resolveEventFiles must NOT attach files referenced only inside SKILL.md (even for admins!).
  const adminUser = { login: 'admin', admin: true }
  const attachedNone = await resolveEventFiles(
    { projects } as Parameters<typeof resolveEventFiles>[0],
    adminUser as Parameters<typeof resolveEventFiles>[1],
    { text: expandedNoUserMentions, scope: 'app' },
  )
  assert.deepEqual(attachedNone, [])

  // Case 2: Explicit user mentions before the delimiter still work normally.
  const expandedWithUserMentions = `@app @role:coder @plan:user-plan check @file:src/auth.ts\n\n---\n[Skill: code-review]\n${skillBody}`
  assert.deepEqual(extractFileMentions(expandedWithUserMentions), ['src/auth.ts'])
  assert.deepEqual(
    extractProjectMentions(expandedWithUserMentions, projects).map((p) => p.name),
    ['app'],
  )
  assert.deepEqual(
    extractRoleMentions(expandedWithUserMentions, ROLES).map((r) => r.name),
    ['coder'],
  )
  assert.deepEqual(
    extractPlanMentions(expandedWithUserMentions, plans).map((p) => p.slug),
    ['user-plan'],
  )
  const attachedUserOnly = await resolveEventFiles(
    { projects } as Parameters<typeof resolveEventFiles>[0],
    adminUser as Parameters<typeof resolveEventFiles>[1],
    { text: expandedWithUserMentions },
  )
  assert.deepEqual(
    attachedUserOnly.map((f) => f.path),
    ['src/auth.ts'],
  )
})

test('resolveAttachedFiles validates paths and metadata without file-count caps, size truncation, or binary rejection', async () => {
  const root = tempDir('sa-files-test-')
  const projDir = join(root, 'proj')
  const otherProjDir = join(root, 'other-proj')
  const outsideDir = join(root, 'outside')
  mkdirSync(join(projDir, 'src'), { recursive: true })
  mkdirSync(otherProjDir, { recursive: true })
  mkdirSync(outsideDir, { recursive: true })

  writeFileSync(join(projDir, 'src', 'app.ts'), 'export const answer = 42;\n')
  writeFileSync(join(otherProjDir, 'shared.md'), '# Shared doc\n')
  writeFileSync(join(outsideDir, 'secret.txt'), 'TOP_SECRET_VALUE\n')
  const bigSize = 256 * 1024 + 200
  writeFileSync(join(projDir, 'big.log'), 'A'.repeat(bigSize))
  const binBytes = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x00, 0x01, 0x02])
  writeFileSync(join(projDir, 'image.png'), binBytes)
  symlinkSync(join(outsideDir, 'secret.txt'), join(projDir, 'leak-link.txt'))
  const manyRelPaths: string[] = []
  for (let i = 0; i < 12; i++) {
    const rel = `src/f-${i}.ts`
    writeFileSync(join(projDir, rel), `export const n = ${i};\n`)
    manyRelPaths.push(rel)
  }

  // Non-admin user inside projDir.
  const userFiles = await resolveAttachedFiles(
    [
      'src/app.ts',
      join(otherProjDir, 'shared.md'),
      '../outside/secret.txt',
      'leak-link.txt',
      join(outsideDir, 'secret.txt'),
      'big.log',
      'image.png',
      'missing.ts',
      'src',
      '~other/foo.txt',
      ...manyRelPaths,
    ],
    {
      projectRoot: projDir,
      projectRoots: [projDir, otherProjDir],
      allowHostPaths: false,
    },
  )

  const byPath = new Map(userFiles.map((f) => [f.path, f]))
  assert.equal(userFiles.length, 10 + manyRelPaths.length)
  const appFile = byPath.get('src/app.ts')!
  assert.equal(appFile.resolvedPath, realpathSync(join(projDir, 'src', 'app.ts')))
  assert.equal(appFile.sizeBytes, 'export const answer = 42;\n'.length)
  assert.equal('content' in appFile, false)
  assert.equal(
    byPath.get(join(otherProjDir, 'shared.md'))?.resolvedPath,
    realpathSync(join(otherProjDir, 'shared.md')),
  )
  assert.match(byPath.get('../outside/secret.txt')?.error ?? '', /escapes project directory/)
  assert.match(byPath.get('leak-link.txt')?.error ?? '', /escapes project directory/)
  assert.match(byPath.get(join(outsideDir, 'secret.txt'))?.error ?? '', /admin permission required/)
  assert.equal(byPath.get('big.log')?.sizeBytes, bigSize)
  assert.equal(byPath.get('big.log')?.error, undefined)
  assert.equal(byPath.get('image.png')?.sizeBytes, binBytes.length)
  assert.equal(byPath.get('image.png')?.error, undefined)
  assert.equal(byPath.get('missing.ts')?.missing, true)
  assert.match(byPath.get('src')?.error ?? '', /not a regular file/)
  assert.match(byPath.get('~other/foo.txt')?.error ?? '', /unsupported tilde/)
  for (const rel of manyRelPaths) {
    assert.equal(byPath.get(rel)?.resolvedPath, realpathSync(join(projDir, rel)))
  }

  assert.match(formatAttachedFileContext(appFile), /Read it directly with your file tools/)
  assert.match(formatAttachedFileContext(byPath.get('image.png')!), /\(7 bytes\)/)
  assert.match(formatAttachedFileContext(byPath.get('missing.ts')!), /file not found/)

  // Admin can attach arbitrary host files outside projects.
  const adminFiles = await resolveAttachedFiles([join(outsideDir, 'secret.txt')], {
    projectRoot: projDir,
    projectRoots: [projDir],
    allowHostPaths: true,
  })
  assert.equal(adminFiles[0]?.resolvedPath, realpathSync(join(outsideDir, 'secret.txt')))
  assert.equal(adminFiles[0]?.sizeBytes, 'TOP_SECRET_VALUE\n'.length)

  // Git workspace with unmaterialized clone preserves relative reference without failing.
  const gitRef = await resolveAttachedFiles(['src/index.ts'], {
    allowHostPaths: false,
    gitWorkspace: true,
  })
  assert.deepEqual(gitRef, [{ path: 'src/index.ts' }])
  assert.match(formatAttachedFileContext(gitRef[0]), /inside the workspace directory/)
})

test('@role overrides project.ownerRole and Router role, and @file forwards verified paths without leaking contents', async () => {
  const localDir = tempDir('sa-role-file-proj-')
  const externalDir = tempDir('sa-role-file-ext-')
  mkdirSync(join(localDir, 'src'), { recursive: true })
  mkdirSync(externalDir, { recursive: true })
  const secretSentinel = 'UNIQUE_ATTACHED_FILE_BODY_SHOULD_NOT_BE_IN_CONTEXT'
  const timeoutFile = join(localDir, 'src', 'timeout.ts')
  const followupFile = join(externalDir, 'followup.md')
  writeFileSync(timeoutFile, `// ${secretSentinel}\nexport const timeoutMs = 500;\n`)
  writeFileSync(followupFile, 'FOLLOWUP_SPEC_BODY\n')

  const projects: ProjectConfig[] = [
    {
      name: 'backend',
      kind: 'local',
      path: localDir,
      ownerRole: 'coder',
      description: 'API service',
    },
  ]
  const session = new RecordingMainSession()
  // Router proposes `researcher`, project ownerRole is `coder`, user explicitly writes `@reviewer`.
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'accept', role: 'researcher' }]
  const roleSessions = new RecordingRoleSessions()
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [{ type: 'report', status: 'ready', summary: 'Follow-up done' }]
      : [{ type: 'report', status: 'waiting', summary: 'Reviewed initial timeout file' }],
  )
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-rev': agent, 'w-res': agent },
      profiles: PROFILES,
      workRoot: tempDbPath() + '.work',
    }),
    settings: SETTINGS,
    roles: ROLES,
    projects,
  })

  const askFiles = await resolveAttachedFiles(['src/timeout.ts'], {
    projectRoot: localDir,
    projectRoots: [localDir],
    allowHostPaths: true,
  })
  const evAsk: GuiEvent = {
    source: 'gui',
    kind: 'instruct',
    requestId: 'm-1',
    login: 'alice',
    text: '@backend @reviewer 请排查 @file:src/timeout.ts 的超时逻辑',
    files: askFiles,
  }
  hub.receive(evAsk)
  await hub.drain()

  const tickets = hub.tickets()
  assert.equal(tickets.length, 1)
  assert.equal(tickets[0].project, 'backend')
  assert.equal(tickets[0].role, 'reviewer')
  assert.equal(agent.starts.length, 1)
  assert.equal(agent.starts[0].dir, resolve(localDir))
  // Workspace-internal files do not need redundant extraDirs.
  assert.equal(agent.starts[0].extraDirs, undefined)

  // EvalContext carries path names only, never file body.
  assert.equal(session.evalContexts.length, 1)
  assert.deepEqual(session.evalContexts[0].mentionedRoles, ['reviewer'])
  assert.deepEqual(session.evalContexts[0].mentionedFiles, ['src/timeout.ts'])
  assert.equal(JSON.stringify(session.evalContexts[0]).includes(secretSentinel), false)

  // RoleCard & worker prompt must stay isolated from attached file contents.
  assert.equal(JSON.stringify(roleSessions.cards[0]).includes(secretSentinel), false)
  assert.equal(agent.starts[0].prompt.includes(secretSentinel), false)

  // RoleTicketContext carries verified file metadata; worker context.json contains `source: 'file'` path reference.
  const realTimeoutFile = realpathSync(timeoutFile)
  const roleCtx = roleSessions.contexts[0]
  assert.ok(roleCtx && !('error' in roleCtx))
  if (roleCtx && !('error' in roleCtx)) {
    assert.equal(roleCtx.project?.name, 'backend')
    assert.equal(roleCtx.files?.[0]?.path, 'src/timeout.ts')
    assert.equal(roleCtx.files?.[0]?.resolvedPath, realTimeoutFile)
    assert.equal('content' in (roleCtx.files?.[0] ?? {}), false)
  }
  const askContextJson = JSON.parse(readFileSync(agent.starts[0].contextFile, 'utf8')) as {
    items: { source: string; url: string; title?: string; text: string }[]
  }
  const fileItem = askContextJson.items.find((i) => i.source === 'file')
  assert.ok(fileItem)
  assert.equal(fileItem?.title, 'src/timeout.ts')
  assert.equal(fileItem?.url, pathToFileURL(realTimeoutFile).href)
  assert.match(fileItem?.text ?? '', /Read it directly with your file tools/)
  assert.equal(fileItem?.text.includes(secretSentinel), false)

  // Follow-up reply attaches an external host file and passes its realpath parent in extraDirs.
  const followFiles = await resolveAttachedFiles([followupFile], {
    projectRoot: localDir,
    projectRoots: [localDir],
    allowHostPaths: true,
  })
  const evFollow: GuiEvent = {
    source: 'gui',
    kind: 'reply',
    thread: 'gui:m-1',
    requestId: 'm-2',
    login: 'alice',
    text: `补充规范 @file:${followupFile}`,
    files: followFiles,
  }
  hub.receive(evFollow)
  await hub.drain()

  assert.equal(agent.starts.length, 2)
  const realFollowupFile = realpathSync(followupFile)
  assert.deepEqual(agent.starts[1].extraDirs, [dirname(realFollowupFile)])
  const followContextJson = JSON.parse(readFileSync(agent.starts[1].contextFile, 'utf8')) as {
    items: { source: string; url: string; title?: string; text: string }[]
  }
  const followFileItem = followContextJson.items.find(
    (i) => i.source === 'file' && i.title === followupFile,
  )
  assert.ok(followFileItem)
  assert.equal(followFileItem?.url, pathToFileURL(realFollowupFile).href)
  assert.equal(followFileItem?.text.includes('FOLLOWUP_SPEC_BODY'), false)
  const roleCtxAfter = roleSessions.engine.ticketContext(tickets[0].id)
  if (!('error' in roleCtxAfter)) {
    assert.equal(
      roleCtxAfter.inputs.some((i) => i.text.includes('FOLLOWUP_SPEC_BODY')),
      false,
    )
    assert.ok(roleCtxAfter.files?.some((f) => f.resolvedPath === realFollowupFile))
  }

  await hub.close()
})

test('roleless execution forwards attached @file path references and external extraDirs into worker', async () => {
  const localDir = tempDir('sa-roleless-file-')
  const outsideDir = tempDir('sa-roleless-ext-')
  mkdirSync(outsideDir, { recursive: true })
  const notesFile = join(localDir, 'notes.txt')
  const specFile = join(outsideDir, 'spec.pdf')
  writeFileSync(notesFile, 'ROLELESS_FILE_CONTENT\n')
  writeFileSync(specFile, Buffer.from([0x25, 0x50, 0x44, 0x46, 0x00, 0x01]))
  const agent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'Read notes' },
  ])
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: new RecordingMainSession(),
    executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }),
    settings: DEFAULT_SETTINGS,
    projects: [{ name: 'notes-proj', kind: 'local', path: localDir }],
  })

  const files = await resolveAttachedFiles(['notes.txt', specFile], {
    projectRoot: localDir,
    projectRoots: [localDir],
    allowHostPaths: true,
  })
  const evRoleless: GuiEvent = {
    source: 'gui',
    kind: 'instruct',
    requestId: 'r-less-1',
    login: 'alice',
    text: `@notes-proj summarize @file:notes.txt and @file:${specFile}`,
    files,
  }
  hub.receive(evRoleless)
  await hub.drain()

  assert.equal(agent.starts.length, 1)
  const realNotes = realpathSync(notesFile)
  const realSpec = realpathSync(specFile)
  assert.deepEqual(agent.starts[0].extraDirs, [dirname(realSpec)])
  const ctxJson = JSON.parse(readFileSync(agent.starts[0].contextFile, 'utf8')) as {
    items: { source: string; url: string; text: string }[]
  }
  assert.ok(
    ctxJson.items.some((i) => i.source === 'file' && i.url === pathToFileURL(realNotes).href),
  )
  assert.ok(
    ctxJson.items.some((i) => i.source === 'file' && i.url === pathToFileURL(realSpec).href),
  )
  assert.equal(JSON.stringify(ctxJson).includes('ROLELESS_FILE_CONTENT'), false)

  await hub.close()
})

test('direct @reviewer mention places on readonly reviewer capability even with review.capability configured', async () => {
  const localDir = tempDir('sa-rev-readonly-')
  const readonlyProfiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
    {
      id: 'w-rev',
      agent: 'codex',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['reviewer.readonly'],
      capabilities: ['tools:readonly'],
    },
  ]
  const readonlySettings: Settings = {
    ...DEFAULT_SETTINGS,
    defaultRole: 'coder',
    placement: {
      ...DEFAULT_SETTINGS.placement,
      classes: {
        'coder.high': { needs: ['tools:write'] },
        'reviewer.readonly': { needs: ['tools:readonly'], forbid: ['tools:write'] },
      },
    },
    review: { role: 'reviewer', capability: 'reviewer.readonly', maxRounds: 2 },
  }
  const revAgent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', verdict: 'changes', summary: 'Found unhandled edge case' },
  ])
  const coderAgent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'Should not run' },
  ])
  const dbPath = tempDbPath()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new RecordingMainSession(),
    executor: new Runner({
      agents: { 'w-coder': coderAgent, 'w-rev': revAgent },
      profiles: readonlyProfiles,
      workRoot: dbPath + '.work',
    }),
    settings: readonlySettings,
    roles: ROLES.filter((r) => r.name === 'coder' || r.name === 'reviewer'),
    projects: [{ name: 'api', kind: 'local', path: localDir, ownerRole: 'coder' }],
  })

  const ev: GuiEvent = {
    source: 'gui',
    kind: 'instruct',
    requestId: 'rev-ro-1',
    login: 'alice',
    text: '@api @reviewer audit error handling',
  }
  hub.receive(ev)
  await hub.drain()

  const tickets = hub.tickets()
  assert.equal(tickets.length, 1)
  assert.equal(tickets[0].role, 'reviewer')
  assert.equal(coderAgent.starts.length, 0)
  assert.equal(revAgent.starts.length, 1)
  assert.equal(revAgent.starts[0].dir, resolve(localDir))

  await hub.close()

  const verifyDb = new DatabaseSync(dbPath)
  const conv = readConversation(verifyDb)
  verifyDb.close()
  assert.ok(
    conv.some(
      (item) =>
        item.speaker === 'role' &&
        item.role === 'reviewer' &&
        item.ticketId === tickets[0].id &&
        item.verdict === 'changes',
    ),
  )

  assert.equal(
    summarizeTicketTitle('@role:"my role" @file:"a b.md" Check timeout bug', 't-1', 'T-1'),
    'Check timeout bug',
  )
  assert.equal(summarizeTicketTitle("@role:'ops lead' Fix crash", 't-2', 'T-2'), 'Fix crash')
  assert.equal(
    summarizeTicketTitle('让 @tester 在某个工单中提出对自身提示词的修改建议。', 't-3', 'T-3'),
    '让 @tester 在某个工单中提出对自身提示词的修改建议。',
  )
  assert.equal(
    summarizeTicketTitle('/plan @coder 检查 @file:"src/hub/roles.ts" 里的权限', 't-4', 'T-4'),
    '检查 src/hub/roles.ts 里的权限',
  )
  assert.equal(
    summarizeTicketTitle('查看 https://example.com/1 里的日志', 't-5', 'T-5').includes('  '),
    false,
  )
  assert.equal(summarizeTicketTitle('@coder @demo', 'fix-login', 'T-6'), 'Fix login')
})
