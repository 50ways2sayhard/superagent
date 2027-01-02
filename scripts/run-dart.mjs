#!/usr/bin/env node
import { dirname, join } from 'node:path'
import {
  FVMRC_PATH,
  GUI_DIR,
  invokeSdk,
  isDirectExecution,
  isExecutableFile,
  readRequiredFlutterVersion,
  resolveSdkExecutable,
  resolveUserOverride,
} from './lib/fvm-sdk-runner.mjs'

export { readRequiredFlutterVersion }

const DART_SDK_CONFIG = {
  toolName: 'dart',
  envVar: 'DART_BIN',
  formatVersionLabel: (requiredVersion) =>
    requiredVersion ? `Dart (via Flutter ${requiredVersion}, pinned in .fvmrc)` : 'Dart',
  extraChecks: ['Sibling `dart` next to FLUTTER_BIN (if set)'],
  fvmCheckLabel: '`fvm` on PATH (`fvm dart`)',
  installTarget: 'Dart/Flutter',
  // Sibling dart next to FLUTTER_BIN (if set, matching run-flutter.mjs precedence)
  resolveFallbackOverride: ({ env, binName }) => {
    if (typeof env.FLUTTER_BIN === 'string' && env.FLUTTER_BIN.trim().length > 0) {
      const flutterResolved = resolveUserOverride(env.FLUTTER_BIN, env)
      if (flutterResolved) {
        const siblingDart = join(dirname(flutterResolved), binName)
        if (isExecutableFile(siblingDart)) {
          return siblingDart
        }
      }
    }
    return undefined
  },
}

export function resolveDartExecutable({ env = process.env, fvmrcPath = FVMRC_PATH } = {}) {
  return resolveSdkExecutable(DART_SDK_CONFIG, { env, fvmrcPath })
}

export function runDart(
  args,
  { env = process.env, guiDir = env.RUN_DART_CWD || GUI_DIR, fvmrcPath = FVMRC_PATH } = {},
) {
  if (!Array.isArray(args) || args.length === 0) {
    console.error('Usage: node scripts/run-dart.mjs <dart-args...>')
    return 1
  }

  const resolved = resolveDartExecutable({ env, fvmrcPath })
  if (!resolved.ok) {
    console.error(resolved.error)
    return 1
  }

  return invokeSdk(resolved, args, { cwd: guiDir, env })
}

if (isDirectExecution(import.meta.filename)) {
  process.exit(runDart(process.argv.slice(2)))
}
