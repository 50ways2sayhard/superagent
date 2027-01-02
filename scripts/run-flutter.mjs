#!/usr/bin/env node
import { existsSync } from 'node:fs'
import { join } from 'node:path'
import {
  FVMRC_PATH,
  GUI_DIR,
  invokeSdk,
  isDirectExecution,
  readRequiredFlutterVersion,
  resolveSdkExecutable,
} from './lib/fvm-sdk-runner.mjs'

export { readRequiredFlutterVersion }

const FLUTTER_SDK_CONFIG = {
  toolName: 'flutter',
  envVar: 'FLUTTER_BIN',
  formatVersionLabel: (requiredVersion) =>
    requiredVersion ? `Flutter ${requiredVersion} (pinned in .fvmrc)` : 'Flutter',
  installTarget: 'Flutter',
}

export function resolveFlutterExecutable({ env = process.env, fvmrcPath = FVMRC_PATH } = {}) {
  return resolveSdkExecutable(FLUTTER_SDK_CONFIG, { env, fvmrcPath })
}

export function shouldBootstrapPubGet(args, guiDir = GUI_DIR) {
  const subcommand = args[0]
  if (subcommand !== 'analyze' && subcommand !== 'test') return false
  if (!args.includes('--no-pub')) return false
  return !existsSync(join(guiDir, '.dart_tool', 'package_config.json'))
}

export function runFlutter(
  args,
  { env = process.env, guiDir = GUI_DIR, fvmrcPath = FVMRC_PATH } = {},
) {
  if (!Array.isArray(args) || args.length === 0) {
    console.error('Usage: node scripts/run-flutter.mjs <flutter-args...>')
    return 1
  }

  const resolved = resolveFlutterExecutable({ env, fvmrcPath })
  if (!resolved.ok) {
    console.error(resolved.error)
    return 1
  }

  if (shouldBootstrapPubGet(args, guiDir)) {
    const pubStatus = invokeSdk(resolved, ['pub', 'get', '--enforce-lockfile'], {
      cwd: guiDir,
      env,
    })
    if (pubStatus !== 0) {
      return pubStatus
    }
  }

  return invokeSdk(resolved, args, { cwd: guiDir, env })
}

if (isDirectExecution(import.meta.filename)) {
  process.exit(runFlutter(process.argv.slice(2)))
}
