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
  const versionLabel = requiredVersion ? `Flutter ${requiredVersion} (pinned in .fvmrc)` : 'Flutter'
  const lines = [
    `Error: Could not find ${versionLabel}.`,
    ...(detail ? [detail] : []),
    'Checked in order:',
    '  1. FLUTTER_BIN environment variable',
    '  2. `fvm` on PATH',
    ...(requiredVersion
      ? [`  3. ~/fvm/versions/${requiredVersion}/bin/${IS_WINDOWS ? 'flutter.bat' : 'flutter'}`]
      : ['  3. ~/fvm/versions/<version>/bin/flutter (from .fvmrc)']),
    '  4. `flutter` on PATH',
    requiredVersion
      ? `Install Flutter ${requiredVersion} (for example via \`fvm install ${requiredVersion}\`) or set FLUTTER_BIN.`
      : 'Install Flutter or set FLUTTER_BIN.',
  ]
  return lines.join('\n')
}

export function resolveFlutterExecutable({ env = process.env, fvmrcPath = FVMRC_PATH } = {}) {
  const requiredVersion = readRequiredFlutterVersion(fvmrcPath)

  // 1. Explicit FLUTTER_BIN override
  if (typeof env.FLUTTER_BIN === 'string' && env.FLUTTER_BIN.trim().length > 0) {
    const resolved = resolveUserOverride(env.FLUTTER_BIN, env)
    if (!resolved) {
      return {
        ok: false,
        requiredVersion,
        error: formatMissingSdkError(
          requiredVersion,
          `FLUTTER_BIN is set to "${env.FLUTTER_BIN.trim()}", which was not found or is not executable.`,
        ),
      }
    }
    return { ok: true, command: resolved, prefixArgs: [], requiredVersion }
  }

  // 2. fvm on PATH
  const fvmBin = findOnPath('fvm', env)
  if (fvmBin) {
    return { ok: true, command: fvmBin, prefixArgs: ['flutter'], requiredVersion }
  }

  // 3. ~/fvm/versions/<version>/bin/flutter from .fvmrc
  if (requiredVersion) {
    const home = env.HOME || env.USERPROFILE || homedir()
    if (home) {
      const cacheBin = join(
        home,
        'fvm',
        'versions',
        requiredVersion,
        'bin',
        IS_WINDOWS ? 'flutter.bat' : 'flutter',
      )
      if (isExecutableFile(cacheBin)) {
        return { ok: true, command: cacheBin, prefixArgs: [], requiredVersion }
      }
    }
  }

  // 4. flutter on PATH
  const flutterBin = findOnPath('flutter', env)
  if (flutterBin) {
    return { ok: true, command: flutterBin, prefixArgs: [], requiredVersion }
  }

  return {
    ok: false,
    requiredVersion,
    error: formatMissingSdkError(requiredVersion),
  }
}

export function shouldBootstrapPubGet(args, guiDir = GUI_DIR) {
  const subcommand = args[0]
  if (subcommand !== 'analyze' && subcommand !== 'test') return false
  if (!args.includes('--no-pub')) return false
  return !existsSync(join(guiDir, '.dart_tool', 'package_config.json'))
}

function invokeFlutter(executable, args, { cwd = GUI_DIR, env = process.env } = {}) {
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
    const pubStatus = invokeFlutter(resolved, ['pub', 'get', '--enforce-lockfile'], {
      cwd: guiDir,
      env,
    })
    if (pubStatus !== 0) {
      return pubStatus
    }
  }

  return invokeFlutter(resolved, args, { cwd: guiDir, env })
}

function canonicalPath(p) {
  try {
    return realpathSync(p)
  } catch {
    return resolve(p)
  }
}

const isDirectExecution =
  typeof process.argv[1] === 'string' &&
  canonicalPath(process.argv[1]) === canonicalPath(fileURLToPath(import.meta.url))

if (isDirectExecution) {
  process.exit(runFlutter(process.argv.slice(2)))
}
