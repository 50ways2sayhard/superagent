import { spawnSync } from 'node:child_process'
import { accessSync, constants, existsSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { delimiter, join, resolve } from 'node:path'

const LIB_DIR = import.meta.dirname
export const REPO_ROOT = resolve(LIB_DIR, '../..')
export const GUI_DIR = resolve(REPO_ROOT, 'clients/gui')
export const FVMRC_PATH = resolve(REPO_ROOT, '.fvmrc')
export const IS_WINDOWS = process.platform === 'win32'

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

export function isExecutableFile(candidate) {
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

export function findOnPath(name, env = process.env) {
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

export function resolveUserOverride(rawBin, env = process.env) {
  const trimmed = rawBin.trim()
  if (!trimmed) return undefined
  if (trimmed.includes('/') || trimmed.includes('\\')) {
    const candidate = resolve(trimmed)
    return isExecutableFile(candidate) ? candidate : null
  }
  return findOnPath(trimmed, env) ?? null
}

export function formatMissingSdkError(
  {
    toolName,
    envVar,
    formatVersionLabel,
    extraChecks = [],
    fvmCheckLabel = '`fvm` on PATH',
    installTarget = toolName,
  },
  requiredVersion,
  detail,
) {
  const versionLabel = formatVersionLabel(requiredVersion)
  const binName = IS_WINDOWS ? `${toolName}.bat` : toolName
  const checks = [
    `${envVar} environment variable`,
    ...extraChecks,
    fvmCheckLabel,
    requiredVersion
      ? `~/fvm/versions/${requiredVersion}/bin/${binName}`
      : `~/fvm/versions/<version>/bin/${toolName} (from .fvmrc)`,
    `\`${toolName}\` on PATH`,
  ]
  const lines = [
    `Error: Could not find ${versionLabel}.`,
    ...(detail ? [detail] : []),
    'Checked in order:',
    ...checks.map((check, index) => `  ${index + 1}. ${check}`),
    requiredVersion
      ? `Install Flutter ${requiredVersion} (for example via \`fvm install ${requiredVersion}\`) or set ${envVar}.`
      : `Install ${installTarget} or set ${envVar}.`,
  ]
  return lines.join('\n')
}

export function resolveSdkExecutable(config, { env = process.env, fvmrcPath = FVMRC_PATH } = {}) {
  const { toolName, envVar, resolveFallbackOverride } = config
  const requiredVersion = readRequiredFlutterVersion(fvmrcPath)
  const binName = IS_WINDOWS ? `${toolName}.bat` : toolName

  // 1. Explicit environment variable override
  const rawOverride = env[envVar]
  if (typeof rawOverride === 'string' && rawOverride.trim().length > 0) {
    const resolved = resolveUserOverride(rawOverride, env)
    if (!resolved) {
      return {
        ok: false,
        requiredVersion,
        error: formatMissingSdkError(
          config,
          requiredVersion,
          `${envVar} is set to "${rawOverride.trim()}", which was not found or is not executable.`,
        ),
      }
    }
    return { ok: true, command: resolved, prefixArgs: [], requiredVersion }
  }

  // Optional tool-specific fallback override (e.g. sibling `dart` next to FLUTTER_BIN)
  if (typeof resolveFallbackOverride === 'function') {
    const fallbackBin = resolveFallbackOverride({ env, binName })
    if (fallbackBin) {
      return { ok: true, command: fallbackBin, prefixArgs: [], requiredVersion }
    }
  }

  // fvm on PATH
  const fvmBin = findOnPath('fvm', env)
  if (fvmBin) {
    return { ok: true, command: fvmBin, prefixArgs: [toolName], requiredVersion }
  }

  // ~/fvm/versions/<version>/bin/<tool> from .fvmrc
  if (requiredVersion) {
    const home = env.HOME || env.USERPROFILE || homedir()
    if (home) {
      const cacheBin = join(home, 'fvm', 'versions', requiredVersion, 'bin', binName)
      if (isExecutableFile(cacheBin)) {
        return { ok: true, command: cacheBin, prefixArgs: [], requiredVersion }
      }
    }
  }

  // <tool> on PATH
  const pathBin = findOnPath(toolName, env)
  if (pathBin) {
    return { ok: true, command: pathBin, prefixArgs: [], requiredVersion }
  }

  return {
    ok: false,
    requiredVersion,
    error: formatMissingSdkError(config, requiredVersion),
  }
}

export function invokeSdk(executable, args, { cwd = GUI_DIR, env = process.env } = {}) {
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

function canonicalPath(filePath) {
  try {
    return realpathSync(filePath)
  } catch {
    return resolve(filePath)
  }
}

export function isDirectExecution(moduleFilename, argv = process.argv) {
  return typeof argv[1] === 'string' && canonicalPath(argv[1]) === canonicalPath(moduleFilename)
}
