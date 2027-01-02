// Focused unit, determinism, and bounded-concurrency regression tests for src/hub/shared/fs-browse.ts.
import assert from 'node:assert/strict'
import { createHook } from 'node:async_hooks'
import { mkdirSync, mkdtempSync, symlinkSync, writeFileSync } from 'node:fs'
import { mkdir, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import type { ProjectConfig } from '../../src/config/defaults.ts'
import {
  FS_BROWSE_CONCURRENCY,
  listDirectories,
  listFsEntries,
  mapWithConcurrency,
  searchFiles,
} from '../../src/hub/shared/fs-browse.ts'

function withTempDir(prefix: string): { dir: string; cleanup: () => Promise<void> } {
  const dir = mkdtempSync(join(tmpdir(), prefix))
  return {
    dir,
    cleanup: () => rm(dir, { recursive: true, force: true }),
  }
}

function deferred<T = void>(): {
  promise: Promise<T>
  resolve: (value: T) => void
  reject: (err: unknown) => void
} {
  let resolve!: (value: T) => void
  let reject!: (err: unknown) => void
  const promise = new Promise<T>((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

async function measureFsConcurrency<T>(
  fn: () => Promise<T>,
): Promise<{ result: T; peakInFlight: number; totalFsOps: number }> {
  let inFlight = 0
  let peakInFlight = 0
  let totalFsOps = 0
  const active = new Set<number>()
  const hook = createHook({
    init(asyncId, type) {
      if (type === 'FSREQCALLBACK' || type === 'FSREQPROMISE') {
        active.add(asyncId)
        inFlight++
        totalFsOps++
        if (inFlight > peakInFlight) peakInFlight = inFlight
      }
    },
    after(asyncId) {
      if (active.delete(asyncId)) inFlight--
    },
    destroy(asyncId) {
      if (active.delete(asyncId)) inFlight--
    },
  })
  hook.enable()
  try {
    const result = await fn()
    return { result, peakInFlight, totalFsOps }
  } finally {
    hook.disable()
  }
}

test('mapWithConcurrency enforces exact concurrency limit, preserves order, and stops sibling workers on rejection', async () => {
  assert.deepEqual(await mapWithConcurrency([], 4, async () => 1), [])

  // Deterministic barrier-based concurrency check (no libuv timing assumptions).
  const items = Array.from({ length: 10 }, (_, i) => i)
  const gates = items.map(() => deferred<number>())
  let active = 0
  let peakActive = 0

  const runPromise = mapWithConcurrency(items, 3, async (item, idx) => {
    active++
    if (active > peakActive) peakActive = active
    try {
      return await gates[idx].promise
    } finally {
      active--
    }
  })

  // Exactly 3 workers should be active before any gate resolves.
  assert.equal(active, 3)
  assert.equal(peakActive, 3)

  // Resolve out of order to verify output order matches input indices.
  for (let i = 0; i < items.length; i++) {
    gates[i].resolve(items[i] * 10)
    await Promise.resolve()
  }
  const results = await runPromise
  assert.equal(peakActive, 3)
  assert.deepEqual(
    results,
    items.map((n) => n * 10),
  )

  // Rejection fail-fast: once one worker rejects, sibling workers must not pull further items.
  const failGates = Array.from({ length: 6 }, () => deferred<number>())
  const started: number[] = []
  const boom = new Error('simulated worker failure')

  const failingPromise = mapWithConcurrency([0, 1, 2, 3, 4, 5], 2, async (item, idx) => {
    started.push(item)
    return await failGates[idx].promise
  })

  assert.deepEqual(started, [0, 1])
  failGates[0].reject(boom)
  failGates[1].resolve(10)

  await assert.rejects(failingPromise, (err) => err === boom)
  assert.deepEqual(started, [0, 1])
})

test('listFsEntries and listDirectories preserve sorting, hidden toggle, symlinks, sensitive blocking, and 500-entry truncation', async () => {
  const proj = withTempDir('sa-fsb-proj-')
  const outside = withTempDir('sa-fsb-out-')
  try {
    mkdirSync(join(proj.dir, 'repo-dir', '.git'), { recursive: true })
    mkdirSync(join(proj.dir, 'plain-dir'), { recursive: true })
    mkdirSync(join(proj.dir, '.hidden-dir'), { recursive: true })
    writeFileSync(join(proj.dir, 'alpha.txt'), 'hello')
    writeFileSync(join(proj.dir, '.env'), 'SECRET=1\n')
    writeFileSync(join(proj.dir, '.hidden-note'), 'note')
    writeFileSync(join(outside.dir, 'host.txt'), 'outside')

    // Symlinks: inside file, inside dir, outside file, broken symlink, symlink to .env
    symlinkSync(join(proj.dir, 'alpha.txt'), join(proj.dir, 'inside-file-link.txt'))
    symlinkSync(join(proj.dir, 'plain-dir'), join(proj.dir, 'inside-dir-link'))
    symlinkSync(join(outside.dir, 'host.txt'), join(proj.dir, 'escape-file-link.txt'))
    symlinkSync(join(proj.dir, 'does-not-exist'), join(proj.dir, 'broken-link.txt'))
    symlinkSync(join(proj.dir, '.env'), join(proj.dir, 'env-alias.txt'))

    const projects: ProjectConfig[] = [{ name: 'proj', kind: 'local', path: proj.dir }]

    // Admin listing sees all valid entries (broken symlink omitted), dirs before files, case-insensitive sort.
    const adminRes = await listFsEntries({
      path: proj.dir,
      showHidden: true,
      projects,
      allowHostPaths: true,
    })
    assert.ok(!('error' in adminRes))
    assert.equal(adminRes.truncated, false)
    assert.deepEqual(
      adminRes.entries.map((e) => ({ name: e.name, kind: e.kind, isGit: e.isGit })),
      [
        { name: '.hidden-dir', kind: 'dir', isGit: false },
        { name: 'inside-dir-link', kind: 'dir', isGit: false },
        { name: 'plain-dir', kind: 'dir', isGit: false },
        { name: 'repo-dir', kind: 'dir', isGit: true },
        { name: '.env', kind: 'file', isGit: undefined },
        { name: '.hidden-note', kind: 'file', isGit: undefined },
        { name: 'alpha.txt', kind: 'file', isGit: undefined },
        { name: 'env-alias.txt', kind: 'file', isGit: undefined },
        { name: 'escape-file-link.txt', kind: 'file', isGit: undefined },
        { name: 'inside-file-link.txt', kind: 'file', isGit: undefined },
      ],
    )
    const insideFileEntry = adminRes.entries.find((e) => e.name === 'inside-file-link.txt')
    assert.equal(insideFileEntry?.sizeBytes, 5)

    // Non-admin listing filters out escaping symlinks and sensitive files (both direct and via symlink).
    const nonAdminRes = await listFsEntries({
      path: proj.dir,
      showHidden: true,
      projects,
      allowHostPaths: false,
    })
    assert.ok(!('error' in nonAdminRes))
    assert.equal(nonAdminRes.parent, null)
    assert.deepEqual(
      nonAdminRes.entries.map((e) => e.name),
      [
        '.hidden-dir',
        'inside-dir-link',
        'plain-dir',
        'repo-dir',
        '.hidden-note',
        'alpha.txt',
        'inside-file-link.txt',
      ],
    )

    // listDirectories omits files and hidden dirs by default.
    const dirsRes = await listDirectories({ path: proj.dir })
    assert.ok(!('error' in dirsRes))
    assert.deepEqual(
      dirsRes.entries.map((e) => ({ name: e.name, isGit: e.isGit })),
      [
        { name: 'inside-dir-link', isGit: false },
        { name: 'plain-dir', isGit: false },
        { name: 'repo-dir', isGit: true },
      ],
    )
  } finally {
    await Promise.all([proj.cleanup(), outside.cleanup()])
  }
})

test('listFsEntries keeps peak in-flight fs ops at or below FS_BROWSE_CONCURRENCY on mixed and symlink-heavy directories', async () => {
  const mixed = withTempDir('sa-fsb-mixed-')
  const symlinksOnly = withTempDir('sa-fsb-syms-')
  try {
    const targetFile = join(mixed.dir, 'file-000.txt')
    await mapWithConcurrency(
      Array.from({ length: 505 }, (_, i) => i),
      32,
      (i) => writeFile(join(mixed.dir, `file-${String(i).padStart(3, '0')}.txt`), `body-${i}`),
    )
    await mapWithConcurrency(
      Array.from({ length: 25 }, (_, i) => i),
      32,
      (i) => symlink(targetFile, join(mixed.dir, `link-${String(i).padStart(3, '0')}.txt`)),
    )
    await mapWithConcurrency(
      Array.from({ length: 64 }, (_, i) => i),
      32,
      (i) => symlink(targetFile, join(symlinksOnly.dir, `sym-${String(i).padStart(3, '0')}.txt`)),
    )

    const mixedProjects: ProjectConfig[] = [{ name: 'mixed', kind: 'local', path: mixed.dir }]
    const mixedRun = await measureFsConcurrency(() =>
      listFsEntries({
        path: mixed.dir,
        projects: mixedProjects,
        allowHostPaths: false,
      }),
    )
    assert.ok(!('error' in mixedRun.result))
    assert.equal(mixedRun.result.entries.length, 500)
    assert.equal(mixedRun.result.truncated, true)
    assert.equal(mixedRun.result.entries[0].name, 'file-000.txt')
    assert.equal(mixedRun.result.entries[499].name, 'file-499.txt')
    assert.ok(
      mixedRun.totalFsOps > FS_BROWSE_CONCURRENCY,
      `expected mixed non-admin totalFsOps > ${FS_BROWSE_CONCURRENCY}, got ${mixedRun.totalFsOps}`,
    )
    assert.ok(
      mixedRun.peakInFlight <= FS_BROWSE_CONCURRENCY,
      `expected mixed non-admin peakInFlight <= ${FS_BROWSE_CONCURRENCY}, got ${mixedRun.peakInFlight}`,
    )

    const symRun = await measureFsConcurrency(() =>
      listFsEntries({
        path: symlinksOnly.dir,
        allowHostPaths: true,
      }),
    )
    assert.ok(!('error' in symRun.result))
    assert.equal(symRun.result.entries.length, 64)
    assert.equal(symRun.result.truncated, false)
    assert.equal(symRun.result.entries[0].name, 'sym-000.txt')
    assert.equal(symRun.result.entries[63].name, 'sym-063.txt')
    assert.ok(
      symRun.totalFsOps > FS_BROWSE_CONCURRENCY,
      `expected symlink-heavy totalFsOps > ${FS_BROWSE_CONCURRENCY}, got ${symRun.totalFsOps}`,
    )
    assert.ok(
      symRun.peakInFlight <= FS_BROWSE_CONCURRENCY,
      `expected symlink-heavy peakInFlight <= ${FS_BROWSE_CONCURRENCY}, got ${symRun.peakInFlight}`,
    )
  } finally {
    await Promise.all([mixed.cleanup(), symlinksOnly.cleanup()])
  }
})

test('searchFiles bounds fs concurrency (<= FS_BROWSE_CONCURRENCY) and returns identical ranked matches with guards and cycle detection', async () => {
  const proj = withTempDir('sa-fsb-search-')
  const outside = withTempDir('sa-fsb-search-out-')
  try {
    // Build a multi-directory tree wide enough to exercise parallel BFS waves.
    for (let i = 0; i < 12; i++) {
      const d = join(proj.dir, `pkg-${String(i).padStart(2, '0')}`, 'src')
      mkdirSync(d, { recursive: true })
      writeFileSync(join(d, `index-${i}.ts`), `export const i = ${i}\n`)
    }
    writeFileSync(join(proj.dir, 'pkg-01', 'src', 'target.ts'), 'exact prefix\n')
    writeFileSync(join(proj.dir, 'pkg-02', 'src', 'my-target-file.ts'), 'name contains\n')
    mkdirSync(join(proj.dir, 'target-dir', 'nested'), { recursive: true })
    writeFileSync(join(proj.dir, 'target-dir', 'nested', 'helper.ts'), 'relpath contains\n')

    // Ignored dir, sensitive file, outside symlink, inside symlink, and symlink cycle.
    mkdirSync(join(proj.dir, 'node_modules', 'pkg'), { recursive: true })
    writeFileSync(join(proj.dir, 'node_modules', 'pkg', 'target.ts'), 'ignored\n')
    writeFileSync(join(proj.dir, '.env'), 'target=secret\n')
    writeFileSync(join(outside.dir, 'target-outside.ts'), 'outside\n')
    symlinkSync(join(outside.dir, 'target-outside.ts'), join(proj.dir, 'target-escape.ts'))
    symlinkSync(join(proj.dir, 'pkg-01', 'src', 'target.ts'), join(proj.dir, 'target-link.ts'))
    symlinkSync(proj.dir, join(proj.dir, 'pkg-00', 'cycle-root'))

    // Depth > MAX_SEARCH_DEPTH (6) should not be visited.
    const deepDir = join(proj.dir, 'd1', 'd2', 'd3', 'd4', 'd5', 'd6', 'd7')
    mkdirSync(deepDir, { recursive: true })
    writeFileSync(join(deepDir, 'target-too-deep.ts'), 'deep\n')

    const projects: ProjectConfig[] = [{ name: 'app', kind: 'local', path: proj.dir }]
    const run = await measureFsConcurrency(() =>
      searchFiles({
        projects,
        project: 'app',
        query: 'target',
        allowHostPaths: false,
      }),
    )
    assert.ok(!('error' in run.result))
    assert.equal(run.result.truncated, false)
    assert.ok(
      run.totalFsOps > FS_BROWSE_CONCURRENCY,
      `expected searchFiles totalFsOps > ${FS_BROWSE_CONCURRENCY}, got ${run.totalFsOps}`,
    )
    assert.ok(
      run.peakInFlight <= FS_BROWSE_CONCURRENCY,
      `expected searchFiles peakInFlight <= ${FS_BROWSE_CONCURRENCY}, got ${run.peakInFlight}`,
    )

    // Expected ranking:
    // rank 0 (name startsWith 'target'): target-link.ts (len 14), pkg-01/src/target.ts (len 20)
    // rank 1 (name includes 'target'): pkg-02/src/my-target-file.ts
    // rank 2 (relPath includes 'target'): target-dir/nested/helper.ts
    assert.deepEqual(
      run.result.matches.map((m) => ({
        name: m.name,
        relativePath: m.relativePath,
        project: m.project,
      })),
      [
        { name: 'target-link.ts', relativePath: 'target-link.ts', project: 'app' },
        { name: 'target.ts', relativePath: 'pkg-01/src/target.ts', project: 'app' },
        { name: 'my-target-file.ts', relativePath: 'pkg-02/src/my-target-file.ts', project: 'app' },
        { name: 'helper.ts', relativePath: 'target-dir/nested/helper.ts', project: 'app' },
      ],
    )
    for (const m of run.result.matches) {
      assert.equal(typeof m.sizeBytes, 'number')
    }
  } finally {
    await Promise.all([proj.cleanup(), outside.cleanup()])
  }
})

test('searchFiles is deterministic across runs when hitting MAX_SEARCH_VISITED (3,000)', async () => {
  const proj = withTempDir('sa-fsb-visited-')
  try {
    // Create 16 subdirectories with 195 files each (3,120 total > MAX_SEARCH_VISITED 3,000).
    const dirs = Array.from({ length: 16 }, (_, d) =>
      join(proj.dir, `dir-${String(d).padStart(2, '0')}`),
    )
    await mapWithConcurrency(dirs, 16, (sub) => mkdir(sub, { recursive: true }))
    const filePaths: string[] = []
    for (const sub of dirs) {
      for (let f = 0; f < 195; f++) {
        filePaths.push(join(sub, `item-${String(f).padStart(3, '0')}.txt`))
      }
    }
    await mapWithConcurrency(filePaths, 32, (p) => writeFile(p, 'x'))

    const projects: ProjectConfig[] = [{ name: 'big', kind: 'local', path: proj.dir }]
    const first = await searchFiles({
      projects,
      project: 'big',
      query: 'item-00',
      limit: 50,
      allowHostPaths: false,
    })
    assert.ok(!('error' in first))
    assert.equal(first.truncated, true)
    assert.equal(first.matches.length, 50)

    for (let run = 0; run < 3; run++) {
      const next = await searchFiles({
        projects,
        project: 'big',
        query: 'item-00',
        limit: 50,
        allowHostPaths: false,
      })
      assert.ok(!('error' in next))
      assert.equal(next.truncated, true)
      assert.deepEqual(next.matches, first.matches)
    }
  } finally {
    await proj.cleanup()
  }
})
