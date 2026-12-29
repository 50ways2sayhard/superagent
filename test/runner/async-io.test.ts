import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, readdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { Runner, type SkillSource } from '../../src/adapters/runner/runner.ts'
import {
  discoverLocalSkills,
  listSkillFiles,
  readLocalSkillFile,
} from '../../src/adapters/runner/runtime.ts'
import { SkillCache } from '../../src/adapters/runner/skill-cache.ts'
import { skillHash, type SkillBundle, type SkillRef } from '../../src/protocol/skills.ts'
import { ScriptedAgent } from '../support/fakes.ts'

async function runWithConcurrentTimer<T>(work: () => Promise<T>): Promise<{
  result: T
  timerTicks: number
}> {
  let timerTicks = 0
  let active = true
  const schedule = () => {
    setImmediate(() => {
      if (!active) return
      timerTicks += 1
      schedule()
    })
  }
  schedule()
  try {
    const result = await work()
    return { result, timerTicks }
  } finally {
    active = false
  }
}

test('async I/O: Runner.reloadSkills, readSkillFile, prepareWorkspace, and SkillCache.ensure yield to concurrent timers', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'sa-async-io-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))

  // Create 20 skills with multiple files including 64 KiB payloads.
  const skillsDir = join(root, 'skills')
  const payload = Buffer.alloc(64 * 1024, 'x')
  for (let i = 0; i < 20; i++) {
    const dir = join(skillsDir, `skill-${String(i).padStart(2, '0')}`)
    mkdirSync(join(dir, 'refs'), { recursive: true })
    writeFileSync(
      join(dir, 'SKILL.md'),
      `---\nname: skill-${i}\ndescription: Async skill ${i}\n---\n# Skill ${i}\n`,
    )
    writeFileSync(join(dir, 'refs', 'data.txt'), payload)
  }

  const discovered = await discoverLocalSkills([{ path: skillsDir, bind: 'always' }])
  assert.equal(discovered.length, 20)

  const workRoot = join(root, 'work')
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({
    agent,
    workRoot,
    localSkills: discovered,
    localSkillConfigs: [{ path: skillsDir, bind: 'always' }],
  })

  // 1. Runner.reloadSkills yields to setImmediate while scanning directories asynchronously.
  const reloadRun = await runWithConcurrentTimer(() => runner.reloadSkills())
  assert.equal(reloadRun.result.length, 20)
  assert.ok(reloadRun.timerTicks > 0, 'reloadSkills must yield to the event loop')

  // 2. Runner.readSkillFile yields to setImmediate while reading files asynchronously.
  const readRun = await runWithConcurrentTimer(async () => {
    const out = []
    for (let i = 0; i < 20; i++) {
      out.push(
        await runner.readSkillFile(`skills/skill-${String(i).padStart(2, '0')}`, 'refs/data.txt'),
      )
    }
    return out
  })
  assert.equal(readRun.result.filter(Boolean).length, 20)
  assert.ok(readRun.timerTicks > 0, 'readSkillFile must yield to the event loop')

  // 3. Runner.prepareWorkspace (via launch) yields to setImmediate during async workspace setup.
  runner.attach({
    started() {},
    accepted() {},
    report() {},
    ended() {},
  })
  const wsRun = await runWithConcurrentTimer(async () => {
    runner.launch({
      assignmentId: 'A-async-ws',
      ticketId: 'T-async-ws',
      shortName: 'ws-async',
      prompt: 'test async workspace',
      context: [],
    })
    await runner.idle()
  })
  assert.equal(agent.starts.length, 1)
  assert.ok(wsRun.timerTicks > 0, 'prepareWorkspace must yield to the event loop')

  // 4. SkillCache.ensure yields to setImmediate while writing bundle files asynchronously.
  const files: Record<string, string> = {
    'SKILL.md': Buffer.from('---\nname: remote\n---\nRemote body\n').toString('base64'),
  }
  for (let i = 0; i < 25; i++) {
    files[`refs/chunk-${i}.txt`] = Buffer.alloc(16 * 1024, 'y').toString('base64')
  }
  const version = skillHash(files)
  const bundle: SkillBundle = { name: 'pack/remote', version, files }
  const source: SkillSource = {
    async fetch(_ref: SkillRef) {
      return bundle
    },
  }
  const cache = new SkillCache(join(root, 'cache-work'), source)
  const cacheRun = await runWithConcurrentTimer(() =>
    cache.ensure([{ name: bundle.name, version: bundle.version }]),
  )
  assert.equal(cacheRun.result.length, 1)
  assert.ok(cacheRun.timerTicks > 0, 'SkillCache.ensure must yield to the event loop')
})

test('SkillCache cleans up temporary directories when bundle write fails on bad path', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'sa-cache-cleanup-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))

  const files: Record<string, string> = {
    'SKILL.md': Buffer.from('# ok').toString('base64'),
    '../escape.txt': Buffer.from('nope').toString('base64'),
  }
  const version = skillHash(files)
  const cache = new SkillCache(root, {
    async fetch() {
      return { name: 'pack/bad', version, files }
    },
  })

  await assert.rejects(
    () => cache.ensure([{ name: 'pack/bad', version }]),
    /bad path \.\.\/escape\.txt/,
  )

  const packSkillDir = join(root, '.skills', 'pack', 'bad')
  const leftover = readdirSync(packSkillDir).filter((name) => name.includes('.tmp-'))
  assert.deepEqual(leftover, [], 'temporary directory must be removed after failed bundle write')
})

test('async runtime guards: symlink escape, 512 KiB size limit, and atomic reloadSkills on failure', async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'sa-async-guards-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))

  const outsideFile = join(root, 'outside.txt')
  writeFileSync(outsideFile, 'OUTSIDE_SECRET')

  const skillDir = join(root, 'local', 'guarded')
  mkdirSync(skillDir, { recursive: true })
  writeFileSync(join(skillDir, 'SKILL.md'), '---\ndescription: Guarded v1\n---\nBody\n')
  writeFileSync(join(skillDir, 'oversize.bin'), Buffer.alloc(512 * 1024 + 1, 'z'))
  symlinkSync(outsideFile, join(skillDir, 'escape-link.txt'))

  const files = await listSkillFiles(skillDir)
  assert.ok(files.includes('SKILL.md'))
  assert.ok(!files.includes('escape-link.txt'), 'symlink escaping root must be excluded')

  const discovered = await discoverLocalSkills([{ path: join(root, 'local'), bind: 'always' }])
  assert.equal(discovered.length, 1)
  assert.equal(await readLocalSkillFile(discovered[0], 'escape-link.txt'), null)
  assert.equal(await readLocalSkillFile(discovered[0], 'oversize.bin'), null)

  // Atomic reloadSkills: invalid workers.yaml preserves previous in-memory snapshot.
  const badWorkersYaml = join(root, 'workers.yaml')
  writeFileSync(badWorkersYaml, 'profiles: not-a-list\n')
  const runner = new Runner({
    agent: new ScriptedAgent(() => []),
    workRoot: join(root, 'work'),
    localSkills: discovered,
    runnerConfigPath: badWorkersYaml,
  })
  assert.equal(runner.getSkillSummary('local/guarded')?.description, 'Guarded v1')
  await assert.rejects(() => runner.reloadSkills(), /profiles must be a list/)
  assert.equal(runner.getSkillSummary('local/guarded')?.description, 'Guarded v1')
  assert.equal(runner.listSkills().length, 1)
})
