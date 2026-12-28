import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const REPO_ROOT = resolve(import.meta.dirname, '../..')
const SCRIPT_PATH = resolve(REPO_ROOT, 'scripts/setup-githooks.mjs')

test('configures core.hooksPath to .githooks inside a Git worktree', () => {
  const dir = mkdtempSync(join(tmpdir(), 'superagent-setup-hooks-git-'))
  try {
    const init = spawnSync('git', ['init'], { cwd: dir, encoding: 'utf8' })
    assert.equal(init.status, 0, init.stderr)

    const res = spawnSync(process.execPath, [SCRIPT_PATH], {
      cwd: dir,
      encoding: 'utf8',
    })
    assert.equal(res.status, 0, res.stderr)

    const cfg = spawnSync('git', ['config', '--get', 'core.hooksPath'], {
      cwd: dir,
      encoding: 'utf8',
    })
    assert.equal(cfg.status, 0, cfg.stderr)
    assert.equal(cfg.stdout.trim(), '.githooks')
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('exits 0 cleanly outside a Git worktree (e.g. Docker build or tarball)', () => {
  const dir = mkdtempSync(join(tmpdir(), 'superagent-setup-hooks-nogit-'))
  try {
    const res = spawnSync(process.execPath, [SCRIPT_PATH], {
      cwd: dir,
      encoding: 'utf8',
    })
    assert.equal(res.status, 0, res.stderr)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('exits 0 cleanly when git is not on PATH', () => {
  const dir = mkdtempSync(join(tmpdir(), 'superagent-setup-hooks-nobin-'))
  try {
    const res = spawnSync(process.execPath, [SCRIPT_PATH], {
      cwd: dir,
      env: { PATH: '' },
      encoding: 'utf8',
    })
    assert.equal(res.status, 0, res.stderr)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
