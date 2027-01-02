// Tests for P8a: 30-day decay frequency scoring, budgeted on-demand skill catalog,
// `read_skills` on-demand file loading with head+tail truncation & traversal rejection,
// persistence across Hub restart, and PrefixWindowFreezer protection for `stable_skills`.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { basename, join } from 'node:path'
import type { Context } from '@earendil-works/chord/context'
import type { Conversation } from '@earendil-works/pi-durable'
import {
  buildBudgetedSkillCatalog,
  decayedSkillScore,
  nextSkillUsageRecord,
  SKILL_USAGE_DECAY_TAU_MS,
} from '../../src/protocol/skills.ts'
import {
  buildRoleSkillCatalogInputs,
  getSkillUsageScore,
  readSkillContentOnDemand,
  recordSkillUsage,
} from '../../src/hub/services/skill-budget.ts'
import { roleExtension, rolePromptSections } from '../../src/adapters/sessions/role/role-tools.ts'
import { PrefixWindowFreezer } from '../../src/adapters/sessions/shared/prefix-freeze.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type {
  MainSession,
  Candidate,
  Route,
  RelayCard,
} from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import { discoverLocalSkills, summarizeLocalSkill } from '../../src/adapters/runner/runtime.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { openHub } from '../../src/hub/hub.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { DEFAULT_SETTINGS, type RoleConfig } from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import { FakeGitHub, ScriptedAgent, issueComment, tempDbPath } from '../support/fakes.ts'

class ScriptedMainSession implements MainSession {
  engine!: SessionEngine
  routeRole?: string
  bind(e: SessionEngine) {
    this.engine = e
  }
  async route(candidates: Candidate[]): Promise<Route[]> {
    return candidates.map((c) => ({
      triggerId: c.triggerId,
      decision: 'accept' as const,
      ...(this.routeRole ? { role: this.routeRole } : {}),
    }))
  }
  async relay(card: RelayCard): Promise<void> {
    const ctx = this.engine.reportContext(card.reportId)
    if (!('error' in ctx)) this.engine.deliver(card.reportId, ctx.summary ?? ctx.status)
  }
}

class ScriptedRoleSessions implements RoleSessions {
  engine!: RoleEngine
  handler: (engine: RoleEngine, card: RoleCard) => void | Promise<void>
  constructor(handler: (engine: RoleEngine, card: RoleCard) => void | Promise<void>) {
    this.handler = handler
  }
  bind(e: RoleEngine) {
    this.engine = e
  }
  async send(card: RoleCard): Promise<void> {
    await this.handler(this.engine, card)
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
]

test('decayedSkillScore and nextSkillUsageRecord apply exact 30-day exponential decay', () => {
  const t0 = 1_700_000_000_000
  const r1 = nextSkillUsageRecord(undefined, t0)
  assert.deepEqual(r1, { score: 1, lastUsedAt: t0, totalUses: 1 })
  assert.equal(decayedSkillScore(r1, t0), 1)
  assert.ok(Math.abs(decayedSkillScore(r1, t0 + SKILL_USAGE_DECAY_TAU_MS) - Math.exp(-1)) < 1e-12)
  assert.equal(decayedSkillScore(undefined, t0), 0)
  assert.equal(decayedSkillScore({ score: -5, lastUsedAt: t0, totalUses: 1 }, t0), 0)

  const r2 = nextSkillUsageRecord(r1, t0 + SKILL_USAGE_DECAY_TAU_MS, 1)
  assert.ok(Math.abs(r2.score - (Math.exp(-1) + 1)) < 1e-12)
  assert.equal(r2.totalUses, 2)
  assert.equal(r2.lastUsedAt, t0 + SKILL_USAGE_DECAY_TAU_MS)
})

test('buildBudgetedSkillCatalog ranks by usageScore, downgrades full -> compact -> index, and stays within budget', () => {
  const longDesc = 'A'.repeat(240)
  const entries = [
    {
      name: 'cold-alpha',
      description: longDesc,
      files: ['SKILL.md', 'ref.md', 'script.sh'],
      usageScore: 0.1,
    },
    { name: 'hot-beta', description: longDesc, files: ['SKILL.md', 'guide.md'], usageScore: 8.5 },
    {
      name: 'mid-gamma',
      description: 'Medium frequency workflow description that fits compact tier nicely',
      usageScore: 2.0,
    },
  ]
  const res = buildBudgetedSkillCatalog(entries, { budgetChars: 480 })
  assert.ok(res.totalChars <= 480, `catalog exceeded budget: ${res.totalChars}`)
  assert.equal(res.items[0].name, 'hot-beta')
  assert.equal(res.items[0].tier, 'full')
  assert.equal(res.items[1].name, 'mid-gamma')
  assert.ok(res.items[1].tier === 'compact' || res.items[1].tier === 'full')
  assert.equal(res.items[2].name, 'cold-alpha')
  assert.equal(res.items[2].tier, 'index')
  assert.equal(res.truncatedCount, 0)

  // Very tight budget truncates tail items and appends footer hint.
  const manyEntries = Array.from({ length: 8 }, (_, i) => ({
    name: `long-skill-name-${String(i + 1).padStart(2, '0')}`,
    description: longDesc,
    usageScore: 8 - i,
  }))
  const tight = buildBudgetedSkillCatalog(manyEntries, { budgetChars: 220 })
  assert.ok(tight.totalChars <= 220, `tight catalog exceeded budget: ${tight.totalChars}`)
  assert.ok(tight.truncatedCount >= 1)
  assert.match(tight.text, /read_skills\(\) to list all/)

  // Deduplicates by name preserving first occurrence and deterministic tie-breaking.
  const dedup = buildBudgetedSkillCatalog([
    { name: 'first', description: 'one', usageScore: 0 },
    { name: 'first', description: 'duplicate', usageScore: 99 },
    { name: 'second', description: 'two', usageScore: 0 },
  ])
  assert.deepEqual(
    dedup.items.map((x) => x.name),
    ['first', 'second'],
  )
  assert.match(dedup.text, /first: one/)
  assert.doesNotMatch(dedup.text, /duplicate/)
})

test('directSolo prompt never inlines SKILL.md body; read_skills loads on demand, truncates, rejects traversal, and persists usage across restart', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'sa-skill-budget-'))
  const skillPrefix = basename(root)
  const alphaName = `${skillPrefix}/alpha`
  const betaName = `${skillPrefix}/beta`
  const alphaDir = join(root, 'alpha')
  const betaDir = join(root, 'beta')
  mkdirSync(alphaDir, { recursive: true })
  mkdirSync(betaDir, { recursive: true })

  const hugeBody = `HEAD_MARKER\n${'x'.repeat(20_000)}\nTAIL_MARKER`
  writeFileSync(
    join(alphaDir, 'SKILL.md'),
    `---\nname: alpha\ndescription: Alpha heavy skill\n---\n${hugeBody}`,
    'utf8',
  )
  writeFileSync(join(alphaDir, 'reference.md'), 'REF_CONTENT_OK', 'utf8')
  writeFileSync(
    join(betaDir, 'SKILL.md'),
    '---\nname: beta\ndescription: Beta frequent skill\n---\nBETA_SECRET_BODY',
    'utf8',
  )

  const discovered = await discoverLocalSkills([{ path: root }])
  const roles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'Code carefully.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      skills: [alphaName, betaName],
      collaboration: 'solo',
    },
  ]

  // Verify rolePromptSections never inlines body even when `content` is passed.
  const sections = rolePromptSections(roles[0], {
    boundSkills: [
      { name: alphaName, description: 'Alpha heavy skill', content: hugeBody },
      { name: betaName, description: 'Beta frequent skill', content: 'BETA_SECRET_BODY' },
    ],
  })
  const stableSkills = sections.stable[2].text
  assert.match(stableSkills, /On-demand skills/)
  assert.doesNotMatch(stableSkills, /HEAD_MARKER/)
  assert.doesNotMatch(stableSkills, /BETA_SECRET_BODY/)

  const dbPath = tempDbPath()
  let now = 1_700_000_000_000
  const makeHub = (roleHandler: (engine: RoleEngine, card: RoleCard) => void | Promise<void>) => {
    const main = new ScriptedMainSession()
    main.routeRole = 'coder'
    const roleSessions = new ScriptedRoleSessions(roleHandler)
    return openHub({
      dbPath,
      now: () => now,
      allowlist: ['alice'],
      sources: [
        githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
      ],
      mainSession: main,
      roleSessions,
      executor: new Runner({
        agents: {
          'w-coder': new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }]),
        },
        profiles: PROFILES,
        workRoot: `${dbPath}.work`,
        localSkills: discovered,
      }),
      settings: { ...DEFAULT_SETTINGS, defaultRole: 'coder' },
      roles,
    })
  }

  let listBefore: unknown
  let alphaHeadTail: unknown
  let alphaPage2: unknown
  let refFile: unknown
  let traversal: unknown
  let missingFile: unknown
  let missingSkill: unknown
  let betaLoaded: unknown
  const hub1 = makeHub(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    listBefore = await engine.readSkills?.()
    alphaHeadTail = await engine.readSkills?.({ name: alphaName, limit: 600 })
    alphaPage2 = await engine.readSkills?.({ name: alphaName, offset: 100, limit: 250 })
    refFile = await engine.readSkills?.({ name: alphaName, path: 'reference.md' })
    traversal = await engine.readSkills?.({ name: alphaName, path: '../beta/SKILL.md' })
    missingFile = await engine.readSkills?.({ name: alphaName, path: 'nope.md' })
    missingSkill = await engine.readSkills?.({ name: 'ghost' })
    // Load beta four times so it strictly outranks alpha's three valid reads after restart.
    betaLoaded = await engine.readSkills?.({ name: betaName })
    await engine.readSkills?.({ name: betaName })
    await engine.readSkills?.({ name: betaName })
    await engine.readSkills?.({ name: betaName })
    await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'done' })
  })
  hub1.receive(issueComment({ commentId: 9001, body: '@superagent run skill test' }))
  await hub1.drain()
  await hub1.close()

  assert.deepEqual(
    (listBefore as { skills: Array<{ name: string }> }).skills.map((s) => s.name),
    [alphaName, betaName],
  )
  const alphaSkill = (
    alphaHeadTail as {
      skill: { content: string; truncated: boolean; nextOffset?: number; totalChars: number }
    }
  ).skill
  assert.equal(alphaSkill.truncated, true)
  assert.ok(alphaSkill.nextOffset && alphaSkill.nextOffset > 0)
  assert.match(alphaSkill.content, /HEAD_MARKER/)
  assert.match(alphaSkill.content, /TAIL_MARKER/)
  assert.match(alphaSkill.content, /read_skills\(/)
  assert.ok(alphaSkill.content.length <= 600)

  const page2Skill = (
    alphaPage2 as {
      skill: { content: string; offset: number; returnedChars: number; truncated: boolean }
    }
  ).skill
  assert.equal(page2Skill.offset, 100)
  assert.equal(page2Skill.returnedChars, 250)
  assert.equal(page2Skill.truncated, true)

  assert.equal((refFile as { skill: { content: string } }).skill.content, 'REF_CONTENT_OK')
  assert.match((traversal as { error: string }).error, /has no file/)
  assert.deepEqual((missingFile as { availableFiles: string[] }).availableFiles, [
    'SKILL.md',
    'reference.md',
  ])
  assert.match((missingSkill as { error: string }).error, /unknown skill/)
  assert.match((betaLoaded as { skill: { content: string } }).skill.content, /BETA_SECRET_BODY/)

  // Reopen hub after 1 day and verify usage persistence & ranking.
  now += 24 * 60 * 60 * 1000
  let catalogAfterRestart: unknown
  let listAfterRestart: unknown
  const hub2 = makeHub(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    catalogAfterRestart = engine.boundSkillCatalog?.('coder')
    listAfterRestart = await engine.readSkills?.()
    await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'done2' })
  })
  t.after(() => hub2.close())
  hub2.receive(issueComment({ commentId: 9002, body: '@superagent check skill ranking' }))
  await hub2.drain()

  const listed = (listAfterRestart as { skills: Array<{ name: string; usageScore?: number }> })
    .skills
  assert.equal(listed[0].name, betaName)
  assert.equal(listed[1].name, alphaName)
  assert.ok((listed[0].usageScore ?? 0) > (listed[1].usageScore ?? 0))

  const catInputs = catalogAfterRestart as Array<{ name: string; usageScore?: number }>
  const built = buildBudgetedSkillCatalog(catInputs)
  assert.equal(built.items[0].name, betaName)
  assert.equal(built.items[1].name, alphaName)

  // Direct hub_state decay check over 30 more days.
  const db = openStore(dbPath, { readOnly: true })
  t.after(() => db.close())
  const scoreNow = getSkillUsageScore(db, betaName, now)
  const scoreLater = getSkillUsageScore(db, betaName, now + SKILL_USAGE_DECAY_TAU_MS)
  assert.ok(Math.abs(scoreLater / scoreNow - Math.exp(-1)) < 1e-9)
  const inputs = buildRoleSkillCatalogInputs(
    db,
    now,
    [alphaName, betaName],
    await Promise.all(discovered.map(summarizeLocalSkill)),
  )
  assert.equal(inputs.length, 2)
  assert.ok((inputs[1].usageScore ?? 0) > (inputs[0].usageScore ?? 0))
})

test('PrefixWindowFreezer keeps stable_skills byte-identical inside an active compaction window', async () => {
  const freezer = new PrefixWindowFreezer()
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  let catalogVersion = 1
  const role: RoleConfig = {
    name: 'coder',
    prompt: 'Code.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
    workers: ['w-coder'],
    skills: ['alpha', 'beta'],
    collaboration: 'solo',
  }
  const engine = {
    ticketContext: () => ({ error: 'unused' }),
    readReport: () => ({ error: 'unused' }),
    spawn: () => ({ ok: false, error: 'unused' }),
    steer: () => ({ ok: false, error: 'unused' }),
    report: () => ({ ok: true }),
    handback: () => ({ ok: true }),
    boundSkillCatalog: () =>
      catalogVersion === 1
        ? [
            { name: 'alpha', description: 'Alpha v1', usageScore: 1 },
            { name: 'beta', description: 'Beta v1', usageScore: 0 },
          ]
        : [
            { name: 'beta', description: 'Beta v2 promoted', usageScore: 10 },
            { name: 'alpha', description: 'Alpha v1', usageScore: 1 },
          ],
  } as unknown as RoleEngine

  const ext = roleExtension(role, 'T-freeze', engine, { prefixFreezer: freezer })
  const stableSkillsSec = ext.sections!.find((s) => s.key === 'stable_skills')!
  const ctx = {} as Context
  const initialRendered = await stableSkillsSec.render({ shown: {} } as never, ctx)
  assert.equal(typeof initialRendered, 'string')

  // Simulate active compaction window with pi.system already written.
  const fakeRoot = {
    context: async () => ({
      head: { id: 1 },
      entries: [{ id: 2, kind: 'pi.system', data: {} }],
      messages: [
        {
          role: 'system',
          sections: {
            stable_skills: `<stable_skills>\n${initialRendered}\n</stable_skills>`,
          },
        },
      ],
    }),
    submit: async () => ({ id: 3 }),
  } as unknown as Conversation

  await freezer.syncBeforeTurn(fakeRoot, [], ctx)
  // Mutate underlying catalog ordering + usage score mid-window.
  recordSkillUsage(db, 'beta', now, 10)
  catalogVersion = 2
  const midWindowRendered = await stableSkillsSec.render(
    {
      shown: {
        stable_skills: `<stable_skills>\n${initialRendered}\n</stable_skills>`,
      },
    } as never,
    ctx,
  )
  assert.equal(midWindowRendered, initialRendered)
  db.close()
})

test('readSkillContentOnDemand uses getSkillSummary when provided and falls back to listSkills when omitted', async () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const alphaSummary = {
    name: 'alpha',
    version: 'local',
    bind: 'always' as const,
    report: 'none' as const,
    description: 'Alpha skill',
    files: ['SKILL.md', 'refs.md'],
  }

  let listCalls = 0
  let getSummaryCalls = 0
  const listSkills = () => {
    listCalls += 1
    return [alphaSummary]
  }
  const getSkillSummary = (name: string) => {
    getSummaryCalls += 1
    return name === 'alpha' ? alphaSummary : undefined
  }
  const readSkillFile = async (name: string, relPath: string) => {
    if (name === 'alpha' && relPath === 'SKILL.md') {
      return { name: 'alpha', path: 'SKILL.md', content: 'ALPHA_CONTENT' }
    }
    return null
  }

  // With getSkillSummary provided, listSkills is never called (found, missing file, or unknown skill).
  const okRes = await readSkillContentOnDemand({
    db,
    now,
    readSkillFile,
    listSkills,
    getSkillSummary,
    name: 'alpha',
  })
  assert.ok('skill' in okRes)
  assert.equal(okRes.skill.description, 'Alpha skill')
  assert.deepEqual(okRes.skill.files, ['SKILL.md', 'refs.md'])
  assert.equal(okRes.skill.content, 'ALPHA_CONTENT')

  const missingFileRes = await readSkillContentOnDemand({
    db,
    now,
    readSkillFile,
    listSkills,
    getSkillSummary,
    name: 'alpha',
    path: 'nope.md',
  })
  assert.ok('error' in missingFileRes)
  assert.deepEqual(missingFileRes.availableFiles, ['SKILL.md', 'refs.md'])

  const unknownRes = await readSkillContentOnDemand({
    db,
    now,
    readSkillFile,
    listSkills,
    getSkillSummary,
    name: 'ghost',
  })
  assert.ok('error' in unknownRes)
  assert.match(unknownRes.error, /unknown skill/)
  assert.equal(getSummaryCalls, 3)
  assert.equal(listCalls, 0)

  // When getSkillSummary is omitted, falls back cleanly to listSkills().
  const fallbackOk = await readSkillContentOnDemand({
    db,
    now,
    readSkillFile,
    listSkills,
    name: 'alpha',
  })
  assert.ok('skill' in fallbackOk)
  assert.equal(fallbackOk.skill.description, 'Alpha skill')
  assert.equal(listCalls, 1)

  const fallbackUnknown = await readSkillContentOnDemand({
    db,
    now,
    readSkillFile,
    listSkills,
    name: 'ghost',
  })
  assert.ok('error' in fallbackUnknown)
  assert.match(fallbackUnknown.error, /unknown skill/)
  assert.equal(listCalls, 2)

  db.close()
})
