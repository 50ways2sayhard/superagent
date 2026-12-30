#!/usr/bin/env node
import { chmodSync, existsSync, readdirSync, realpathSync, statSync } from 'node:fs'
import { join, resolve } from 'node:path'

function canonicalPath(filePath) {
  try {
    return realpathSync(filePath)
  } catch {
    return resolve(filePath)
  }
}

/**
 * node-pty@1.1.0 ships macOS `prebuilds/darwin-*\/spawn-helper` without `+x`
 * (0644), causing `posix_spawnp failed.` at runtime. Ensure execute bits are
 * set on every darwin spawn-helper present under `node_modules/node-pty`.
 */
export function fixNodePtyPermissions({ cwd = process.cwd(), platform = process.platform } = {}) {
  if (platform !== 'darwin') {
    return 0
  }

  const prebuildsDir = join(cwd, 'node_modules', 'node-pty', 'prebuilds')
  if (!existsSync(prebuildsDir)) {
    return 0
  }

  let entries
  try {
    entries = readdirSync(prebuildsDir, { withFileTypes: true })
  } catch (err) {
    console.error(`Error: Failed to read ${prebuildsDir}: ${err.message}`)
    return 1
  }

  let status = 0
  for (const entry of entries) {
    if (!entry.isDirectory() || !entry.name.startsWith('darwin-')) {
      continue
    }
    const helperPath = join(prebuildsDir, entry.name, 'spawn-helper')
    if (!existsSync(helperPath)) {
      continue
    }
    try {
      const mode = statSync(helperPath).mode & 0o777
      if ((mode & 0o111) !== 0o111) {
        chmodSync(helperPath, mode | 0o111)
      }
    } catch (err) {
      console.error(`Error: Failed to make ${helperPath} executable: ${err.message}`)
      status = 1
    }
  }
  return status
}

const isDirectExecution =
  typeof process.argv[1] === 'string' &&
  canonicalPath(process.argv[1]) === canonicalPath(import.meta.filename)

if (isDirectExecution) {
  process.exit(fixNodePtyPermissions())
}
