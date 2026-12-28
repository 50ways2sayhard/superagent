#!/usr/bin/env node
import { spawnSync } from 'node:child_process'
import { accessSync, constants, existsSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { delimiter, dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url))
const REPO_ROOT = resolve(SCRIPT_DIR, '..')
const GUI_DIR = resolve(REPO_ROOT, 'clients/gui')
const FVMRC_PATH = resolve(REPO_ROOT, '.fvmrc')
const IS_WINDOWS = process.platform === 'win32'

export function readRequiredFlutterVersion(fvmrcPath = FVMRC_PATH) {
  if (!existsSync(fvmrcPath)) return undefined
  try {
    const parsed = JSON.parse(readFileSync(fvmrcPath, 'utf8'))
    if (typeof parsed?.flutter === 'string' && parsed.flutter.trim().length > 0) {
      return parsed.flutter.trim()
    }
  } catch {
    return undefined
  }
  return undefined
}

function isExecutableFile(candidate) {
  try {
    if (!statSync(candidate).isFile()) return false
    if (!IS_WINDOWS) {
      accessSync(candidate, constants.X_OK)
    }
    return true
  } catch {
    return false
  }
}

function findOnPath(name, env = process.env) {
  const pathValue = env.PATH ?? env.Path ?? ''
  if (!pathValue) return undefined
  const extensions = IS_WINDOWS ? ['.bat', '.cmd', '.exe', ''] : ['']
  for (const rawDir of pathValue.split(delimiter)) {
    const dir = rawDir.trim()
    if (!dir) continue
    for (const ext of extensions) {
      const candidate = join(dir, name.endsWith(ext) ? name : `${name}${ext}`)
      if (isExecutableFile(candidate)) return candidate
    }
  }
  return undefined
}

function resolveUserOverride(rawBin, env = process.env) {
  const trimmed = rawBin.trim()
  if (!trimmed) return undefined
  if (trimmed.includes('/') || trimmed.includes('\\')) {
    const candidate = resolve(trimmed)
    return isExecutableFile(candidate) ? candidate : null
  }
  return findOnPath(trimmed, env) ?? null
}

function formatMissingSdkError(requiredVersion, detail) {
  const versionLabel = requiredVersion
    ? `Dart (via Flutter ${requiredVersion}, pinned in .fvmrc)`
    : 'Dart'
  const lines = [
    `Error: Could not find ${versionLabel}.`,
    ...(detail ? [detail] : []),
    'Checked in order:',
    '  1. DART_BIN environment variable',
    '  2. Sibling `dart` next to FLUTTER_BIN (if set)',
    '  3. `fvm` on PATH (`fvm dart`)',
    ...(requiredVersion
      ? [`  4. ~/fvm/versions/${requiredVersion}/bin/${IS_WINDOWS ? 'dart.bat' : 'dart'}`]
      : ['  4. ~/fvm/versions/<version>/bin/dart (from .fvmrc)']),
    '  5. `dart` on PATH',
    requiredVersion
      ? `Install Flutter ${requiredVersion} (for example via \`fvm install ${requiredVersion}\`) or set DART_BIN.`
      : 'Install Dart/Flutter or set DART_BIN.',
  ]
  return lines.join('\n')
}

export function resolveDartExecutable({ env = process.env, fvmrcPath = FVMRC_PATH } = {}) {
  const requiredVersion = readRequiredFlutterVersion(fvmrcPath)
  const dartName = IS_WINDOWS ? 'dart.bat' : 'dart'

  // 1. Explicit DART_BIN override
  if (typeof env.DART_BIN === 'string' && env.DART_BIN.trim().length > 0) {
    const resolved = resolveUserOverride(env.DART_BIN, env)
    if (!resolved) {
      return {
        ok: false,
        requiredVersion,
        error: formatMissingSdkError(
          requiredVersion,
          `DART_BIN is set to "${env.DART_BIN.trim()}", which was not found or is not executable.`,
        ),
      }
    }
    return { ok: true, command: resolved, prefixArgs: [], requiredVersion }
  }

  // 2. Sibling dart next to FLUTTER_BIN (if set, matching run-flutter.mjs precedence)
  if (typeof env.FLUTTER_BIN === 'string' && env.FLUTTER_BIN.trim().length > 0) {
    const flutterResolved = resolveUserOverride(env.FLUTTER_BIN, env)
    if (flutterResolved) {
      const siblingDart = join(dirname(flutterResolved), dartName)
      if (isExecutableFile(siblingDart)) {
        return { ok: true, command: siblingDart, prefixArgs: [], requiredVersion }
      }
    }
  }

  // 3. fvm on PATH
  const fvmBin = findOnPath('fvm', env)
  if (fvmBin) {
    return { ok: true, command: fvmBin, prefixArgs: ['dart'], requiredVersion }
  }

  // 4. ~/fvm/versions/<version>/bin/dart from .fvmrc
  if (requiredVersion) {
    const home = env.HOME || env.USERPROFILE || homedir()
    if (home) {
      const cacheBin = join(home, 'fvm', 'versions', requiredVersion, 'bin', dartName)
      if (isExecutableFile(cacheBin)) {
        return { ok: true, command: cacheBin, prefixArgs: [], requiredVersion }
      }
    }
  }

  // 5. dart on PATH
  const dartBin = findOnPath('dart', env)
  if (dartBin) {
    return { ok: true, command: dartBin, prefixArgs: [], requiredVersion }
  }

  return {
    ok: false,
    requiredVersion,
    error: formatMissingSdkError(requiredVersion),
  }
}

function invokeDart(executable, args, { cwd = GUI_DIR, env = process.env } = {}) {
  const useShell = IS_WINDOWS && /\.(bat|cmd)$/i.test(executable.command)
  const result = spawnSync(executable.command, [...executable.prefixArgs, ...args], {
    cwd,
    env,
    stdio: 'inherit',
    shell: useShell,
  })
  if (result.error) {
    console.error(`Error: Failed to execute "${executable.command}": ${result.error.message}`)
    return 1
  }
  if (result.status !== null) {
    return result.status
  }
  return 1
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

  return invokeDart(resolved, args, { cwd: guiDir, env })
}

function canonicalPath(filePath) {
  try {
    return realpathSync(filePath)
  } catch {
    return resolve(filePath)
  }
}

const isDirectExecution =
  typeof process.argv[1] === 'string' &&
  canonicalPath(process.argv[1]) === canonicalPath(fileURLToPath(import.meta.url))

if (isDirectExecution) {
  process.exit(runDart(process.argv.slice(2)))
}
