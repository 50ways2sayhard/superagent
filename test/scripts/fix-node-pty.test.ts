import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { chmodSync, mkdirSync, mkdtempSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

const REPO_ROOT = resolve(import.meta.dirname, '../..')
const SCRIPT_PATH = resolve(REPO_ROOT, 'scripts/fix-node-pty.mjs')
const SCRIPT_URL = pathToFileURL(SCRIPT_PATH).href

function createFakeNodePtyPrebuilds(root: string): {
  arm64Helper: string
  arm64Node: string
  x64Helper: string
} {
  const arm64Dir = join(root, 'node_modules/node-pty/prebuilds/darwin-arm64')
  const x64Dir = join(root, 'node_modules/node-pty/prebuilds/darwin-x64')
  mkdirSync(arm64Dir, { recursive: true })
  mkdirSync(x64Dir, { recursive: true })
  const arm64Helper = join(arm64Dir, 'spawn-helper')
  const arm64Node = join(arm64Dir, 'pty.node')
  const x64Helper = join(x64Dir, 'spawn-helper')
  writeFileSync(arm64Helper, 'helper')
  writeFileSync(arm64Node, 'node')
  writeFileSync(x64Helper, 'helper')
  chmodSync(arm64Helper, 0o644)
  chmodSync(arm64Node, 0o644)
  chmodSync(x64Helper, 0o644)
  return { arm64Helper, arm64Node, x64Helper }
}

function runFix(cwd: string, platform: string) {
  return spawnSync(
    process.execPath,
    [
      '--input-type=module',
      '-e',
      `import { fixNodePtyPermissions } from ${JSON.stringify(SCRIPT_URL)}; process.exit(fixNodePtyPermissions({ cwd: process.argv[1], platform: process.argv[2] }))`,
      cwd,
      platform,
    ],
    { encoding: 'utf8' },
  )
}

test('adds execute bits to darwin spawn-helper binaries without altering pty.node', () => {
  const dir = mkdtempSync(join(tmpdir(), 'superagent-fix-pty-'))
  try {
    const { arm64Helper, arm64Node, x64Helper } = createFakeNodePtyPrebuilds(dir)

    const first = runFix(dir, 'darwin')
    assert.equal(first.status, 0, first.stderr)
    assert.equal(statSync(arm64Helper).mode & 0o777, 0o755)
    assert.equal(statSync(x64Helper).mode & 0o777, 0o755)
    assert.equal(statSync(arm64Node).mode & 0o777, 0o644)

    // Idempotent second run.
    const second = runFix(dir, 'darwin')
    assert.equal(second.status, 0, second.stderr)
    assert.equal(statSync(arm64Helper).mode & 0o777, 0o755)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('no-ops cleanly on non-darwin platforms and when node-pty is absent', () => {
  const dir = mkdtempSync(join(tmpdir(), 'superagent-fix-pty-skip-'))
  try {
    const absent = spawnSync(process.execPath, [SCRIPT_PATH], { cwd: dir, encoding: 'utf8' })
    assert.equal(absent.status, 0, absent.stderr)

    const { arm64Helper } = createFakeNodePtyPrebuilds(dir)
    const linux = runFix(dir, 'linux')
    assert.equal(linux.status, 0, linux.stderr)
    assert.equal(statSync(arm64Helper).mode & 0o777, 0o644)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
