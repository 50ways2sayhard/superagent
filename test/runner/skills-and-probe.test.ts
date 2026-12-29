import { test } from 'node:test'
import assert from 'node:assert/strict'
import { chmodSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  discoverLocalSkills,
  parseSkillFrontmatter,
  readLocalSkillFile,
  summarizeLocalSkill,
} from '../../src/adapters/runner/runtime.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ScriptedAgent } from '../support/fakes.ts'

test('E8 Skills: parseSkillFrontmatter, summarizeLocalSkill, readLocalSkillFile path-traversal guard, and Runner.reloadSkills', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'sa-e8-skills-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))

  const skillsDir = join(root, 'my-skills')
  const alphaDir = join(skillsDir, 'alpha')
  mkdirSync(join(alphaDir, 'refs'), { recursive: true })
  writeFileSync(
    join(alphaDir, 'SKILL.md'),
    '---\nname: alpha\ndescription: Alpha engineering guide\n---\n# Alpha\nFollow strict checks.\n',
  )
  writeFileSync(join(alphaDir, 'refs', 'checklist.md'), '- Run typecheck\n- Run tests\n')
  writeFileSync(join(root, 'secret.txt'), 'TOP_SECRET_OUTSIDE_SKILL')

  const fm = parseSkillFrontmatter('---\nname: demo\ndescription: Hello\n---\nBody text')
  assert.deepEqual(fm.frontmatter, { name: 'demo', description: 'Hello' })
  assert.equal(fm.body, 'Body text')

  const discovered = await discoverLocalSkills([
    { path: skillsDir, bind: 'match', when: { capability: 'coder.high' } },
  ])
  assert.equal(discovered.length, 1)
  const summary = await summarizeLocalSkill(discovered[0])
  assert.equal(summary.name, 'my-skills/alpha')
  assert.equal(summary.bind, 'match')
  assert.equal(summary.when?.capability, 'coder.high')
  assert.equal(summary.description, 'Alpha engineering guide')
  assert.deepEqual(summary.files, ['SKILL.md', 'refs/checklist.md'])

  // Valid reads work; traversal & absolute paths are blocked.
  const okFile = await readLocalSkillFile(discovered[0], 'refs/checklist.md')
  assert.ok(okFile)
  assert.equal(okFile.path, 'refs/checklist.md')
  assert.match(okFile.content, /Run typecheck/)
  assert.equal(await readLocalSkillFile(discovered[0], '../secret.txt'), null)
  assert.equal(await readLocalSkillFile(discovered[0], '../../secret.txt'), null)
  assert.equal(await readLocalSkillFile(discovered[0], join(root, 'secret.txt')), null)
  assert.equal(await readLocalSkillFile(discovered[0], 'missing.md'), null)

  // Runner.reloadSkills picks up newly added skill directory on disk.
  const runner = new Runner({
    agent: new ScriptedAgent(() => []),
    workRoot: join(root, 'work'),
    localSkills: discovered,
    localSkillConfigs: [{ path: skillsDir, bind: 'always' }],
  })
  assert.equal(runner.listSkills().length, 1)

  const betaDir = join(skillsDir, 'beta')
  mkdirSync(betaDir, { recursive: true })
  writeFileSync(
    join(betaDir, 'SKILL.md'),
    '---\nname: beta\ndescription: Beta skill\n---\n# Beta\n',
  )
  const reloaded = await runner.reloadSkills()
  assert.equal(reloaded.length, 2)
  assert.ok(reloaded.some((s) => s.name === 'my-skills/beta' && s.description === 'Beta skill'))
})

test('E8 Runtime Probe: Runner.probeRuntimes probes configured CLI versions and reports missing binaries', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'sa-e8-probe-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))

  const fakeClaude = join(root, 'fake-claude')
  writeFileSync(fakeClaude, '#!/bin/sh\necho "2.4.1 (Claude Code)"\n')
  chmodSync(fakeClaude, 0o755)

  const fakePi = join(root, 'fake-pi')
  writeFileSync(fakePi, '#!/bin/sh\necho "0.12.3"\n')
  chmodSync(fakePi, 0o755)

  const runner = new Runner({
    agent: new ScriptedAgent(() => []),
    workRoot: join(root, 'work'),
    runtimeBins: {
      claude_code: fakeClaude,
      codex: join(root, 'nonexistent-codex-bin'),
      pi: fakePi,
    },
  })

  const results = await runner.probeRuntimes()
  assert.equal(results.length, 3)
  const claude = results.find((r) => r.agent === 'claude_code')
  const codex = results.find((r) => r.agent === 'codex')
  const pi = results.find((r) => r.agent === 'pi')
  assert.equal(claude?.available, true)
  assert.equal(claude?.version, '2.4.1')
  assert.equal(codex?.available, false)
  assert.ok(codex?.error)
  assert.equal(pi?.available, true)
  assert.equal(pi?.version, '0.12.3')
})

test('E8 Role-bound Skills: Runner.launch injects explicitly requested localSkillNames regardless of match capability', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'sa-e8-role-skills-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))

  const skillsDir = join(root, 'local')
  const tddDir = join(skillsDir, 'tdd')
  const reviewDir = join(skillsDir, 'review')
  mkdirSync(tddDir, { recursive: true })
  mkdirSync(reviewDir, { recursive: true })
  writeFileSync(
    join(tddDir, 'SKILL.md'),
    '---\nname: tdd\ndescription: TDD workflow\n---\n# TDD\nWrite tests first.\n',
  )
  writeFileSync(
    join(reviewDir, 'SKILL.md'),
    '---\nname: review\ndescription: Review workflow\n---\n# Review\n',
  )

  const discovered = await discoverLocalSkills([
    { path: skillsDir, bind: 'match', when: { capability: 'reviewer.readonly' } },
  ])

  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({
    agent,
    workRoot: join(root, 'work'),
    localSkills: discovered,
  })
  runner.attach({
    started() {},
    accepted() {},
    report() {},
    ended() {},
  })

  runner.launch({
    assignmentId: 'A-1',
    ticketId: 'T-1',
    shortName: 't-1',
    prompt: 'Implement feature',
    context: [],
    capability: 'coder.high',
    localSkillNames: ['local/tdd'],
  })
  await runner.idle()

  assert.equal(agent.starts.length, 1)
  assert.deepEqual(
    (agent.starts[0].skills ?? []).map((s) => s.name),
    ['local/tdd'],
  )
})

test('Runner caches listSkills summaries until reloadSkills and protects against caller array mutations', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'sa-skill-cache-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))

  const skillsDir = join(root, 'cached-skills')
  const alphaDir = join(skillsDir, 'alpha')
  mkdirSync(alphaDir, { recursive: true })
  writeFileSync(
    join(alphaDir, 'SKILL.md'),
    '---\nname: alpha\ndescription: Alpha v1\n---\n# Alpha v1\n',
  )

  const discovered = await discoverLocalSkills([{ path: skillsDir, bind: 'always' }])
  // Intentionally omit runnerConfigPath and localSkillConfigs to verify injected localSkills also refresh on reloadSkills.
  const runner = new Runner({
    agent: new ScriptedAgent(() => []),
    workRoot: join(root, 'work'),
    localSkills: discovered,
  })

  const first = runner.listSkills()
  assert.equal(first.length, 1)
  assert.equal(first[0].description, 'Alpha v1')
  assert.deepEqual(first[0].files, ['SKILL.md'])

  // Mutate files on disk; cached listSkills should not re-read disk.
  writeFileSync(
    join(alphaDir, 'SKILL.md'),
    '---\nname: alpha\ndescription: Alpha v2\n---\n# Alpha v2\n',
  )
  writeFileSync(join(alphaDir, 'extra.md'), 'extra')

  const second = runner.listSkills()
  assert.equal(second.length, 1)
  assert.equal(second[0].description, 'Alpha v1')
  assert.deepEqual(second[0].files, ['SKILL.md'])

  // Mutating the returned array must not corrupt the cached list.
  second.pop()
  second.push({
    name: 'injected',
    version: 'local',
    bind: 'always',
    report: 'none',
    files: [],
  })
  const afterMutation = runner.listSkills()
  assert.equal(afterMutation.length, 1)
  assert.equal(afterMutation[0].name, 'cached-skills/alpha')

  // reloadSkills refreshes caches asynchronously and observes disk changes.
  const reloaded = await runner.reloadSkills()
  assert.equal(reloaded.length, 1)
  assert.equal(reloaded[0].description, 'Alpha v2')
  assert.deepEqual(reloaded[0].files, ['SKILL.md', 'extra.md'])
})

test('Runner.getSkillSummary serves precomputed snapshot without disk I/O and preserves first-entry precedence', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'sa-skill-single-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))

  const skillsDir = join(root, 'local')
  const alphaDir = join(skillsDir, 'alpha')
  const betaDir = join(skillsDir, 'beta')
  mkdirSync(alphaDir, { recursive: true })
  mkdirSync(betaDir, { recursive: true })
  writeFileSync(
    join(alphaDir, 'SKILL.md'),
    '---\nname: alpha\ndescription: Alpha v1\n---\nALPHA_BODY\n',
  )
  writeFileSync(
    join(betaDir, 'SKILL.md'),
    '---\nname: beta\ndescription: Beta v1\n---\nBETA_BODY\n',
  )

  const discovered = await discoverLocalSkills([{ path: skillsDir, bind: 'always' }])
  const runner = new Runner({
    agent: new ScriptedAgent(() => []),
    workRoot: join(root, 'work'),
    localSkills: discovered,
  })

  const alpha1 = runner.getSkillSummary('local/alpha')
  assert.equal(alpha1?.description, 'Alpha v1')
  assert.equal(runner.getSkillSummary('local/unknown'), undefined)

  // Update both skills on disk; getSkillSummary/listSkills serve precomputed snapshot without touching disk.
  writeFileSync(
    join(alphaDir, 'SKILL.md'),
    '---\nname: alpha\ndescription: Alpha v2\n---\nALPHA_BODY_V2\n',
  )
  writeFileSync(
    join(betaDir, 'SKILL.md'),
    '---\nname: beta\ndescription: Beta v2\n---\nBETA_BODY_V2\n',
  )

  assert.equal(runner.getSkillSummary('local/alpha')?.description, 'Alpha v1')
  assert.equal(runner.getSkillSummary('local/beta')?.description, 'Beta v1')

  // Reload updates both summaries asynchronously.
  await runner.reloadSkills()
  const listed = runner.listSkills()
  assert.equal(listed.find((s) => s.name === 'local/alpha')?.description, 'Alpha v2')
  assert.equal(listed.find((s) => s.name === 'local/beta')?.description, 'Beta v2')

  // Duplicate skill names preserve first-entry precedence for getSkillSummary and readSkillFile.
  const dup1Dir = join(root, 'dup1')
  const dup2Dir = join(root, 'dup2')
  mkdirSync(dup1Dir, { recursive: true })
  mkdirSync(dup2Dir, { recursive: true })
  writeFileSync(join(dup1Dir, 'SKILL.md'), '---\ndescription: First\n---\nFIRST_BODY\n')
  writeFileSync(join(dup2Dir, 'SKILL.md'), '---\ndescription: Second\n---\nSECOND_BODY\n')

  const dupRunner = new Runner({
    agent: new ScriptedAgent(() => []),
    workRoot: join(root, 'work-dup'),
    localSkills: [
      { name: 'dup', version: 'local', dir: dup1Dir, bind: 'always', report: 'none' },
      { name: 'dup', version: 'local', dir: dup2Dir, bind: 'always', report: 'none' },
    ],
  })
  await dupRunner.reloadSkills()
  assert.equal(dupRunner.getSkillSummary('dup')?.description, 'First')
  assert.match((await dupRunner.readSkillFile('dup', 'SKILL.md'))?.content ?? '', /FIRST_BODY/)
  assert.deepEqual(
    dupRunner.listSkills().map((s) => s.description),
    ['First', 'Second'],
  )
})
