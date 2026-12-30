// Static compatibility checks & prerequisite binary/version probing for `sa-plugin` v1.
// Zero internal imports outside `src/domain/integration.ts` and `src/protocol/extension.ts`.
import { execFile } from 'node:child_process'
import { accessSync, constants, existsSync, statSync } from 'node:fs'
import { access, stat } from 'node:fs/promises'
import { homedir } from 'node:os'
import { delimiter, isAbsolute, join, resolve } from 'node:path'
import type {
  PluginPrerequisiteInstallSpec,
  PluginPrerequisiteSpec,
  PluginPrerequisiteStatus,
  PluginRequirements,
} from '../../../domain/integration.ts'
import { SA_EXT_PROTOCOL_VERSION } from '../../../protocol/extension.ts'

const DEFAULT_HUB_VERSION = '0.6.0'
const DEFAULT_PROBE_TIMEOUT_MS = 3_000
const SEMVER_RE = /(\d+)\.(\d+)(?:\.(\d+))?/
const SAFE_VERSION_CHECK_FLAGS = new Set(['--version', '-version', '-v', '-V', 'version'])
const SAFE_VERSION_CHECK_MODIFIERS = new Set(['--short', '--client', '--json'])

export function validatePrerequisiteCheckArgs(
  rawArgs: readonly string[] | undefined,
): { ok: true; args: string[] } | { ok: false; error: string } {
  if (!rawArgs || rawArgs.length === 0) {
    return { ok: true, args: ['--version'] }
  }
  if (rawArgs.length === 1 && SAFE_VERSION_CHECK_FLAGS.has(rawArgs[0])) {
    return { ok: true, args: [rawArgs[0]] }
  }
  if (
    rawArgs.length === 2 &&
    rawArgs[0] === 'version' &&
    SAFE_VERSION_CHECK_MODIFIERS.has(rawArgs[1])
  ) {
    return { ok: true, args: [rawArgs[0], rawArgs[1]] }
  }
  return {
    ok: false,
    error: `disallowed checkArgs [${rawArgs.join(', ')}] (only safe version-inspection flags are permitted)`,
  }
}

export function parseSemverTuple(raw: string | undefined): [number, number, number] | null {
  if (!raw) return null
  const m = SEMVER_RE.exec(raw.trim())
  if (!m) return null
  return [Number(m[1]), Number(m[2]), m[3] !== undefined ? Number(m[3]) : 0]
}

export function compareSemver(a: string, b: string): number | null {
  const ta = parseSemverTuple(a)
  const tb = parseSemverTuple(b)
  if (!ta || !tb) return null
  for (let i = 0; i < 3; i++) {
    if (ta[i] !== tb[i]) return ta[i] < tb[i] ? -1 : 1
  }
  return 0
}

/**
 * Evaluates simple SemVer conjunction ranges (e.g. `">=0.6.0"`, `">=0.6 <1.0"`, `"=0.6.1"`, `"0.6.0"`).
 * Multiple constraints separated by whitespace or commas must all hold.
 */
export function satisfiesSemverRange(version: string, range: string): boolean {
  const target = parseSemverTuple(version)
  if (!target) return false
  const tokens = range
    .split(/[,\s]+/)
    .map((t) => t.trim())
    .filter(Boolean)
  if (tokens.length === 0) return true
  for (const tok of tokens) {
    const m = /^(>=|<=|>|<|=)?\s*v?(\d+\.\d+(?:\.\d+)?)$/.exec(tok)
    if (!m) return false
    const op = m[1] || '='
    const cmp = compareSemver(version, m[2])
    if (cmp === null) return false
    if (op === '>=' && cmp < 0) return false
    if (op === '<=' && cmp > 0) return false
    if (op === '>' && cmp <= 0) return false
    if (op === '<' && cmp >= 0) return false
    if (op === '=' && cmp !== 0) return false
  }
  return true
}

export function checkPluginCompatibility(
  req: PluginRequirements | undefined,
  opts?: { hubVersion?: string; protocolVersion?: string; platform?: NodeJS.Platform },
): { ok: true } | { ok: false; error: string } {
  if (!req) return { ok: true }
  const expectedProto = opts?.protocolVersion ?? SA_EXT_PROTOCOL_VERSION
  if (req.protocol && req.protocol !== expectedProto) {
    return {
      ok: false,
      error: `plugin requires protocol "${req.protocol}", but Hub supports "${expectedProto}"`,
    }
  }
  const platform = opts?.platform ?? process.platform
  if (req.os && req.os.length > 0) {
    const allowed = req.os.map((o) => o.trim().toLowerCase()).filter(Boolean)
    if (allowed.length > 0 && !allowed.includes(platform)) {
      return {
        ok: false,
        error: `plugin supports OS [${allowed.join(', ')}], current OS is "${platform}"`,
      }
    }
  }
  const hubVersion = opts?.hubVersion ?? DEFAULT_HUB_VERSION
  if (req.hub && !satisfiesSemverRange(hubVersion, req.hub)) {
    return {
      ok: false,
      error: `plugin requires Hub "${req.hub}", current Hub is "${hubVersion}"`,
    }
  }
  return { ok: true }
}

export function selectInstallCommand(
  install: PluginPrerequisiteInstallSpec | undefined,
  platform: NodeJS.Platform = process.platform,
): string | undefined {
  if (!install) return undefined
  if (platform === 'darwin' && install.darwin) return install.darwin
  if (platform === 'linux' && install.linux) return install.linux
  if (platform === 'win32' && install.win32) return install.win32
  return install.default
}

function isExecutableFile(filePath: string, platform: NodeJS.Platform): boolean {
  try {
    if (!existsSync(filePath) || !statSync(filePath).isFile()) return false
    if (platform === 'win32') return true
    accessSync(filePath, constants.X_OK)
    return true
  } catch {
    return false
  }
}

async function isExecutableFileAsync(
  filePath: string,
  platform: NodeJS.Platform,
): Promise<boolean> {
  try {
    const info = await stat(filePath)
    if (!info.isFile()) return false
    if (platform === 'win32') return true
    await access(filePath, constants.X_OK)
    return true
  } catch {
    return false
  }
}

function prepareExecutableSearch(
  command: string,
  env: NodeJS.ProcessEnv,
  platform: NodeJS.Platform,
): {
  expanded: string
  winExts: string[]
  isDirectPath: boolean
  dirs: string[]
} | null {
  const raw = command.trim()
  if (!raw) return null
  const expanded =
    raw === '~' ? homedir() : raw.startsWith('~/') ? join(homedir(), raw.slice(2)) : raw

  const winExts =
    platform === 'win32'
      ? (env.PATHEXT || '.COM;.EXE;.BAT;.CMD')
          .split(';')
          .map((e) => e.trim())
          .filter(Boolean)
      : ['']

  const isDirectPath =
    isAbsolute(expanded) ||
    expanded.includes('/') ||
    (platform === 'win32' && expanded.includes('\\'))

  if (isDirectPath) {
    return { expanded, winExts, isDirectPath: true, dirs: [] }
  }

  const sep = platform === 'win32' ? ';' : delimiter
  const pathVal = env.PATH ?? env.Path ?? ''
  const dirs = pathVal
    .split(sep)
    .map((d) => d.trim())
    .filter(Boolean)
  return { expanded, winExts, isDirectPath: false, dirs }
}

export function resolveExecutableOnPath(
  command: string,
  env: NodeJS.ProcessEnv = process.env,
  platform: NodeJS.Platform = process.platform,
): string | undefined {
  const search = prepareExecutableSearch(command, env, platform)
  if (!search) return undefined

  const checkCandidate = (base: string): string | undefined => {
    if (isExecutableFile(base, platform)) return base
    if (platform === 'win32') {
      for (const ext of search.winExts) {
        if (base.toLowerCase().endsWith(ext.toLowerCase())) continue
        const withExt = `${base}${ext}`
        if (isExecutableFile(withExt, platform)) return withExt
      }
    }
    return undefined
  }

  if (search.isDirectPath) {
    return checkCandidate(resolve(search.expanded))
  }

  for (const dir of search.dirs) {
    const found = checkCandidate(join(dir, search.expanded))
    if (found) return found
  }
  return undefined
}

export async function resolveExecutableOnPathAsync(
  command: string,
  env: NodeJS.ProcessEnv = process.env,
  platform: NodeJS.Platform = process.platform,
): Promise<string | undefined> {
  const search = prepareExecutableSearch(command, env, platform)
  if (!search) return undefined

  const checkCandidate = async (base: string): Promise<string | undefined> => {
    if (await isExecutableFileAsync(base, platform)) return base
    if (platform === 'win32') {
      for (const ext of search.winExts) {
        if (base.toLowerCase().endsWith(ext.toLowerCase())) continue
        const withExt = `${base}${ext}`
        if (await isExecutableFileAsync(withExt, platform)) return withExt
      }
    }
    return undefined
  }

  if (search.isDirectPath) {
    return checkCandidate(resolve(search.expanded))
  }

  for (const dir of search.dirs) {
    const found = await checkCandidate(join(dir, search.expanded))
    if (found) return found
  }
  return undefined
}

export type PrerequisiteExecFn = (
  binary: string,
  args: string[],
  opts: { env: NodeJS.ProcessEnv; timeoutMs: number },
) => Promise<{ stdout: string; stderr: string }>

function defaultExec(
  binary: string,
  args: string[],
  opts: { env: NodeJS.ProcessEnv; timeoutMs: number },
): Promise<{ stdout: string; stderr: string }> {
  return new Promise((resolvePromise, rejectPromise) => {
    execFile(
      binary,
      args,
      { env: opts.env, timeout: opts.timeoutMs, maxBuffer: 512 * 1024 },
      (err, stdout, stderr) => {
        if (err) {
          rejectPromise(err)
          return
        }
        resolvePromise({ stdout: String(stdout ?? ''), stderr: String(stderr ?? '') })
      },
    )
  })
}

function buildPrerequisitePathStatus(
  spec: PluginPrerequisiteSpec,
  resolvedPath: string | undefined,
  platform: NodeJS.Platform,
): PluginPrerequisiteStatus {
  const installCommand = selectInstallCommand(spec.install, platform)
  if (!resolvedPath) {
    return {
      id: spec.id,
      label: spec.label,
      kind: spec.kind,
      command: spec.command,
      ...(spec.optional ? { optional: true } : {}),
      status: 'missing',
      ...(spec.minVersion ? { minVersion: spec.minVersion } : {}),
      ...(installCommand ? { installCommand } : {}),
      ...(spec.install?.manualUrl ? { manualUrl: spec.install.manualUrl } : {}),
      detail: `command "${spec.command}" not found in PATH`,
    }
  }
  return {
    id: spec.id,
    label: spec.label,
    kind: spec.kind,
    command: spec.command,
    ...(spec.optional ? { optional: true } : {}),
    status: 'ok',
    resolvedPath,
    ...(spec.minVersion ? { minVersion: spec.minVersion } : {}),
    ...(installCommand ? { installCommand } : {}),
    ...(spec.install?.manualUrl ? { manualUrl: spec.install.manualUrl } : {}),
  }
}

export function probePrerequisitesSync(
  specs: readonly PluginPrerequisiteSpec[] | undefined,
  opts?: { env?: NodeJS.ProcessEnv; platform?: NodeJS.Platform },
): PluginPrerequisiteStatus[] {
  if (!specs || specs.length === 0) return []
  const platform = opts?.platform ?? process.platform
  const env = opts?.env ?? process.env
  return specs.map((spec) => {
    const resolvedPath = resolveExecutableOnPath(spec.command, env, platform)
    return buildPrerequisitePathStatus(spec, resolvedPath, platform)
  })
}

export async function probePrerequisitesAsync(
  specs: readonly PluginPrerequisiteSpec[] | undefined,
  opts?: { env?: NodeJS.ProcessEnv; platform?: NodeJS.Platform },
): Promise<PluginPrerequisiteStatus[]> {
  if (!specs || specs.length === 0) return []
  const platform = opts?.platform ?? process.platform
  const env = opts?.env ?? process.env
  return Promise.all(
    specs.map(async (spec) => {
      const resolvedPath = await resolveExecutableOnPathAsync(spec.command, env, platform)
      return buildPrerequisitePathStatus(spec, resolvedPath, platform)
    }),
  )
}

export async function probePrerequisite(
  spec: PluginPrerequisiteSpec,
  opts?: {
    env?: NodeJS.ProcessEnv
    platform?: NodeJS.Platform
    exec?: PrerequisiteExecFn
    timeoutMs?: number
  },
): Promise<PluginPrerequisiteStatus> {
  const platform = opts?.platform ?? process.platform
  const env = opts?.env ?? process.env
  const execFn = opts?.exec ?? defaultExec
  const timeoutMs = opts?.timeoutMs ?? DEFAULT_PROBE_TIMEOUT_MS
  const installCommand = selectInstallCommand(spec.install, platform)
  const resolvedPath = await resolveExecutableOnPathAsync(spec.command, env, platform)

  if (!resolvedPath) {
    return {
      id: spec.id,
      label: spec.label,
      kind: spec.kind,
      command: spec.command,
      ...(spec.optional ? { optional: true } : {}),
      status: 'missing',
      ...(spec.minVersion ? { minVersion: spec.minVersion } : {}),
      ...(installCommand ? { installCommand } : {}),
      ...(spec.install?.manualUrl ? { manualUrl: spec.install.manualUrl } : {}),
      detail: `command "${spec.command}" not found in PATH`,
    }
  }

  const validatedArgs = validatePrerequisiteCheckArgs(spec.checkArgs)
  if (!validatedArgs.ok) {
    return {
      id: spec.id,
      label: spec.label,
      kind: spec.kind,
      command: spec.command,
      ...(spec.optional ? { optional: true } : {}),
      status: 'error',
      resolvedPath,
      ...(spec.minVersion ? { minVersion: spec.minVersion } : {}),
      ...(installCommand ? { installCommand } : {}),
      ...(spec.install?.manualUrl ? { manualUrl: spec.install.manualUrl } : {}),
      detail: validatedArgs.error,
    }
  }

  const checkArgs = validatedArgs.args
  try {
    const out = await execFn(resolvedPath, checkArgs, { env, timeoutMs })
    const combined = `${out.stdout}\n${out.stderr}`.trim()
    let detectedVersion: string | undefined
    if (spec.versionRegex) {
      try {
        const re = new RegExp(spec.versionRegex)
        const m = re.exec(combined)
        detectedVersion = (m?.[1] ?? m?.[0])?.trim() || undefined
      } catch {
        detectedVersion = undefined
      }
    }
    if (!detectedVersion) {
      const m = SEMVER_RE.exec(combined)
      detectedVersion = m?.[0]
    }

    if (spec.minVersion) {
      if (!detectedVersion) {
        return {
          id: spec.id,
          label: spec.label,
          kind: spec.kind,
          command: spec.command,
          ...(spec.optional ? { optional: true } : {}),
          status: 'version_mismatch',
          resolvedPath,
          minVersion: spec.minVersion,
          ...(installCommand ? { installCommand } : {}),
          ...(spec.install?.manualUrl ? { manualUrl: spec.install.manualUrl } : {}),
          detail: `could not determine version of "${spec.command}" (requires >= ${spec.minVersion})`,
        }
      }
      const cmp = compareSemver(detectedVersion, spec.minVersion)
      if (cmp !== null && cmp < 0) {
        return {
          id: spec.id,
          label: spec.label,
          kind: spec.kind,
          command: spec.command,
          ...(spec.optional ? { optional: true } : {}),
          status: 'version_mismatch',
          resolvedPath,
          detectedVersion,
          minVersion: spec.minVersion,
          ...(installCommand ? { installCommand } : {}),
          ...(spec.install?.manualUrl ? { manualUrl: spec.install.manualUrl } : {}),
          detail: `detected ${detectedVersion}, requires >= ${spec.minVersion}`,
        }
      }
    }

    return {
      id: spec.id,
      label: spec.label,
      kind: spec.kind,
      command: spec.command,
      ...(spec.optional ? { optional: true } : {}),
      status: 'ok',
      resolvedPath,
      ...(detectedVersion ? { detectedVersion } : {}),
      ...(spec.minVersion ? { minVersion: spec.minVersion } : {}),
      ...(installCommand ? { installCommand } : {}),
      ...(spec.install?.manualUrl ? { manualUrl: spec.install.manualUrl } : {}),
    }
  } catch (err) {
    return {
      id: spec.id,
      label: spec.label,
      kind: spec.kind,
      command: spec.command,
      ...(spec.optional ? { optional: true } : {}),
      status: 'error',
      resolvedPath,
      ...(spec.minVersion ? { minVersion: spec.minVersion } : {}),
      ...(installCommand ? { installCommand } : {}),
      ...(spec.install?.manualUrl ? { manualUrl: spec.install.manualUrl } : {}),
      detail: err instanceof Error ? err.message : String(err),
    }
  }
}

export async function probePrerequisites(
  specs: readonly PluginPrerequisiteSpec[] | undefined,
  opts?: {
    env?: NodeJS.ProcessEnv
    platform?: NodeJS.Platform
    exec?: PrerequisiteExecFn
    timeoutMs?: number
  },
): Promise<PluginPrerequisiteStatus[]> {
  if (!specs || specs.length === 0) return []
  return Promise.all(specs.map((spec) => probePrerequisite(spec, opts)))
}
