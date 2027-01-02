// Focused unit, determinism, and bounded-concurrency regression tests for src/hub/shared/fs-browse.ts.
import assert from 'node:assert/strict'
import { createHook } from 'node:async_hooks'
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import type { ProjectConfig } from '../../src/config/defaults.ts'
import {
  FS_BROWSE_CONCURRENCY,
  listDirectories,
  listFsEntries,
  searchFiles,
} from '../../src/hub/shared/fs-browse.ts'

function withTempDir(prefix: string): { dir: string; cleanup: () => void } {
  const dir = mkdtempSync(join(tmpdir(), prefix))
  return {
    dir,
    cleanup: () => rmSync(dir, { recursive: true, force: true }),
  }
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
    proj.cleanup()
    outside.cleanup()
  }
})

test('listFsEntries keeps peak in-flight fs ops at or below FS_BROWSE_CONCURRENCY on 600-file + 200-symlink and 1,000-symlink directories', async () => {
  const mixed = withTempDir('sa-fsb-mixed-')
  const symlinksOnly = withTempDir('sa-fsb-syms-')
  try {
    const targetFile = join(mixed.dir, 'file-000.txt')
    for (let i = 0; i < 600; i++) {
      writeFileSync(join(mixed.dir, `file-${String(i).padStart(3, '0')}.txt`), `body-${i}`)
    }
    for (let i = 0; i < 200; i++) {
      symlinkSync(targetFile, join(mixed.dir, `link-${String(i).padStart(3, '0')}.txt`))
    }
    for (let i = 0; i < 1000; i++) {
      symlinkSync(targetFile, join(symlinksOnly.dir, `sym-${String(i).padStart(4, '0')}.txt`))
    }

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
      mixedRun.peakInFlight <= FS_BROWSE_CONCURRENCY,
      `expected mixed non-admin peakInFlight <= ${FS_BROWSE_CONCURRENCY}, got ${mixedRun.peakInFlight}`,
    )
    assert.ok(
      mixedRun.peakInFlight > 1,
      `expected bounded parallelism, got ${mixedRun.peakInFlight}`,
    )

    const symRun = await measureFsConcurrency(() =>
      listFsEntries({
        path: symlinksOnly.dir,
        allowHostPaths: true,
      }),
    )
    assert.ok(!('error' in symRun.result))
    assert.equal(symRun.result.entries.length, 500)
    assert.equal(symRun.result.truncated, true)
    assert.equal(symRun.result.entries[0].name, 'sym-0000.txt')
    assert.equal(symRun.result.entries[499].name, 'sym-0499.txt')
    assert.ok(
      symRun.peakInFlight <= FS_BROWSE_CONCURRENCY,
      `expected 1000-symlink peakInFlight <= ${FS_BROWSE_CONCURRENCY}, got ${symRun.peakInFlight}`,
    )
    assert.ok(symRun.peakInFlight > 1, `expected bounded parallelism, got ${symRun.peakInFlight}`)
  } finally {
    mixed.cleanup()
    symlinksOnly.cleanup()
  }
})

test('searchFiles uses bounded parallelism (>1 and <= FS_BROWSE_CONCURRENCY) and returns identical ranked matches with guards and cycle detection', async () => {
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
      run.peakInFlight > 1,
      `expected searchFiles to use >1 in-flight fs op, got ${run.peakInFlight}`,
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
    proj.cleanup()
    outside.cleanup()
  }
})

test('searchFiles is deterministic across runs when hitting MAX_SEARCH_VISITED (3,000)', async () => {
  const proj = withTempDir('sa-fsb-visited-')
  try {
    // Create 16 subdirectories with 250 files each (4,000 total > MAX_SEARCH_VISITED 3,000).
    for (let d = 0; d < 16; d++) {
      const sub = join(proj.dir, `dir-${String(d).padStart(2, '0')}`)
      mkdirSync(sub, { recursive: true })
      for (let f = 0; f < 250; f++) {
        writeFileSync(join(sub, `item-${String(f).padStart(3, '0')}.txt`), 'x')
      }
    }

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
    proj.cleanup()
  }
})
