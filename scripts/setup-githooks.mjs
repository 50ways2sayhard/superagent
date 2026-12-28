#!/usr/bin/env node
import { spawnSync } from 'node:child_process'
import { realpathSync } from 'node:fs'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

function canonicalPath(filePath) {
  try {
    return realpathSync(filePath)
  } catch {
    return resolve(filePath)
  }
}

export function setupGithooks({ cwd = process.cwd(), env = process.env } = {}) {
  const probe = spawnSync('git', ['rev-parse', '--is-inside-work-tree'], {
    cwd,
    env,
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'ignore'],
  })

  if (probe.error || probe.status !== 0 || probe.stdout.trim() !== 'true') {
    return 0
  }

  const config = spawnSync('git', ['config', 'core.hooksPath', '.githooks'], {
    cwd,
    env,
    stdio: 'inherit',
  })

  if (config.error) {
    console.error(`Error: Failed to configure git hooksPath: ${config.error.message}`)
    return 1
  }
  return config.status ?? 0
}

const isDirectExecution =
  typeof process.argv[1] === 'string' &&
  canonicalPath(process.argv[1]) === canonicalPath(fileURLToPath(import.meta.url))

if (isDirectExecution) {
  process.exit(setupGithooks())
}
