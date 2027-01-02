// `.superagent/launch.json` schema parser, validator, writer, and zero-config
// web framework auto-detector (Vite, Next.js, Flutter Web, Node, Astro, Nuxt, Svelte, CRA).
import {
  access,
  constants,
  lstat,
  mkdir,
  open,
  readdir,
  readFile,
  realpath,
} from 'node:fs/promises'
import { basename, dirname, isAbsolute, join, relative, resolve, sep } from 'node:path'
import {
  isLoopbackUrl,
  type DetectedLaunchServer,
  type LaunchConfigFile,
  type LaunchFramework,
  type LaunchServerConfig,
} from '../protocol/preview.ts'

export const LAUNCH_CONFIG_REL_PATH = '.superagent/launch.json'
const VALID_SERVER_NAME_RE = /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$/
const URL_SCHEME_RE = /^[a-zA-Z][a-zA-Z0-9+.-]*:/
const ALLOWED_FRAMEWORKS = new Set<LaunchFramework>([
  'vite',
  'nextjs',
  'flutter',
  'node',
  'astro',
  'nuxt',
  'svelte',
  'cra',
  'custom',
])

export function launchConfigPathFor(workspaceRoot: string): string {
  return join(resolve(workspaceRoot), '.superagent', 'launch.json')
}

function isInsideRoot(root: string, candidate: string): boolean {
  const rel = relative(root, candidate)
  return (
    rel === '' ||
    (rel !== '..' && !rel.startsWith(`..${sep}`) && !rel.startsWith('../') && !isAbsolute(rel))
  )
}

export function formatLaunchFsError(err: unknown, subject = '.superagent/launch.json'): string {
  const code = (err as NodeJS.ErrnoException)?.code
  switch (code) {
    case 'EACCES':
    case 'EPERM':
      return `Permission denied while accessing ${subject}`
    case 'ENOENT':
      return `${subject} does not exist`
    case 'ENOTDIR':
      return `Invalid directory path while accessing ${subject}`
    case 'EISDIR':
      return `${subject} is a directory`
    case 'ELOOP':
      return `${subject} must not be a symbolic link`
    case 'EMFILE':
    case 'ENFILE':
      return `Too many open files while accessing ${subject}`
    case 'ENAMETOOLONG':
      return `Path name is too long for ${subject}`
    case 'EROFS':
      return `Filesystem is read-only while accessing ${subject}`
    case 'ENOSPC':
      return `No space left on device while accessing ${subject}`
    default:
      return code ? `Failed to access ${subject} (${code})` : `Failed to access ${subject}`
  }
}

function hasAsciiControlChar(value: string): boolean {
  for (let i = 0; i < value.length; i++) {
    const code = value.charCodeAt(i)
    if (code <= 0x1f || code === 0x7f) return true
  }
  return false
}

export function validateReadyPath(
  rawValue: unknown,
  rawUrl: string,
  fieldLabel = 'readyPath',
): { ok: true; readyPath: string; resolvedUrl: string } | { ok: false; error: string } {
  if (rawValue !== undefined && typeof rawValue !== 'string') {
    return { ok: false, error: `${fieldLabel} must be a string` }
  }
  if (typeof rawValue === 'string' && hasAsciiControlChar(rawValue)) {
    return { ok: false, error: `${fieldLabel} must not contain ASCII control characters` }
  }
  const trimmed = typeof rawValue === 'string' ? rawValue.trim() : ''
  if (trimmed.startsWith('//') || trimmed.includes('\\') || URL_SCHEME_RE.test(trimmed)) {
    return { ok: false, error: `${fieldLabel} must be a same-origin relative path` }
  }
  const readyPath = trimmed ? (trimmed.startsWith('/') ? trimmed : `/${trimmed}`) : '/'
  if (readyPath.startsWith('//') || readyPath.includes('\\') || hasAsciiControlChar(readyPath)) {
    return { ok: false, error: `${fieldLabel} must be a same-origin relative path` }
  }
  try {
    const base = new URL(rawUrl)
    if (!isLoopbackUrl(base.toString())) {
      return { ok: false, error: `${fieldLabel} requires a loopback base URL` }
    }
    const resolved = new URL(readyPath, base)
    if (resolved.origin !== base.origin || !isLoopbackUrl(resolved.toString())) {
      return {
        ok: false,
        error: `${fieldLabel} must resolve to the same loopback origin`,
      }
    }
    return { ok: true, readyPath, resolvedUrl: resolved.toString() }
  } catch {
    return { ok: false, error: `${fieldLabel} must be a valid relative path` }
  }
}

async function resolveRealPathOrAncestor(
  targetPath: string,
): Promise<{ ok: true; realPath: string } | { ok: false; error: string }> {
  const normalized = resolve(targetPath)
  const suffix: string[] = []
  let current = normalized

  while (true) {
    try {
      const realExisting = await realpath(current)
      const realPath = suffix.length > 0 ? join(realExisting, ...suffix.reverse()) : realExisting
      return { ok: true, realPath }
    } catch (err) {
      const code = (err as NodeJS.ErrnoException)?.code
      if (code === 'ENOENT') {
        try {
          const st = await lstat(current)
          if (st.isSymbolicLink()) {
            return { ok: false, error: 'path traverses a broken symbolic link' }
          }
        } catch {
          // current itself does not exist; walk up to parent
        }
      } else if (code !== 'ENOTDIR') {
        return {
          ok: false,
          error: formatLaunchFsError(err, 'workspace path'),
        }
      }
      const parent = dirname(current)
      if (parent === current) {
        return { ok: true, realPath: normalized }
      }
      suffix.push(basename(current))
      current = parent
    }
  }
}

export async function resolveConfinedCwd(
  workspaceRoot: string,
  rawCwd: string,
  opts?: { requireExisting?: boolean },
): Promise<
  { ok: true; normCwd: string; realCwd: string; realRoot: string } | { ok: false; error: string }
> {
  const root = resolve(workspaceRoot)
  const resolvedCwd = resolve(root, rawCwd)
  if (!isInsideRoot(root, resolvedCwd)) {
    return { ok: false, error: 'escapes workspace root' }
  }

  let realRoot: string
  if (opts?.requireExisting) {
    try {
      realRoot = await realpath(root)
    } catch (err) {
      return {
        ok: false,
        error: formatLaunchFsError(err, 'workspace root'),
      }
    }
  } else {
    const resolvedRoot = await resolveRealPathOrAncestor(root)
    if (!resolvedRoot.ok) {
      return { ok: false, error: resolvedRoot.error }
    }
    realRoot = resolvedRoot.realPath
  }

  const rel = relative(root, resolvedCwd)
  if (rel) {
    const segments = rel.split(sep).filter(Boolean)
    let current = root
    for (const seg of segments) {
      current = join(current, seg)
      try {
        const st = await lstat(current)
        if (st.isSymbolicLink()) {
          let realSeg: string
          try {
            realSeg = await realpath(current)
          } catch {
            return { ok: false, error: 'traverses a broken symbolic link' }
          }
          if (!isInsideRoot(realRoot, realSeg)) {
            return { ok: false, error: 'traverses a symlink pointing outside workspace root' }
          }
        }
      } catch (err) {
        const code = (err as NodeJS.ErrnoException)?.code
        if (code === 'ENOENT') {
          if (opts?.requireExisting) {
            return { ok: false, error: `working directory does not exist: ${rawCwd}` }
          }
          break
        }
        return {
          ok: false,
          error: formatLaunchFsError(err, 'working directory'),
        }
      }
    }
  }

  let realCwd: string
  if (opts?.requireExisting) {
    try {
      realCwd = await realpath(resolvedCwd)
    } catch (err) {
      return {
        ok: false,
        error: formatLaunchFsError(err, 'working directory'),
      }
    }
  } else {
    const resolvedTarget = await resolveRealPathOrAncestor(resolvedCwd)
    if (!resolvedTarget.ok) {
      return { ok: false, error: resolvedTarget.error }
    }
    realCwd = resolvedTarget.realPath
  }

  if (!isInsideRoot(realRoot, realCwd)) {
    return { ok: false, error: 'escapes workspace root' }
  }

  return { ok: true, normCwd: rel || '.', realCwd, realRoot }
}

export async function assertSafeLaunchConfigPath(
  workspaceRoot: string,
): Promise<
  | { ok: true; configPath: string; dirExists: boolean; fileExists: boolean; realRoot: string }
  | { ok: false; configPath: string; error: string }
> {
  const root = resolve(workspaceRoot)
  const superagentDir = join(root, '.superagent')
  const configPath = join(superagentDir, 'launch.json')

  const resolvedRoot = await resolveRealPathOrAncestor(root)
  if (!resolvedRoot.ok) {
    return { ok: false, configPath, error: resolvedRoot.error }
  }
  const realRoot = resolvedRoot.realPath

  let dirStat: Awaited<ReturnType<typeof lstat>>
  try {
    dirStat = await lstat(superagentDir)
  } catch (err) {
    const code = (err as NodeJS.ErrnoException)?.code
    if (code === 'ENOENT' || code === 'ENOTDIR') {
      return { ok: true, configPath, dirExists: false, fileExists: false, realRoot }
    }
    return {
      ok: false,
      configPath,
      error: formatLaunchFsError(err, '.superagent'),
    }
  }

  if (dirStat.isSymbolicLink()) {
    return { ok: false, configPath, error: '.superagent must not be a symbolic link' }
  }
  if (!dirStat.isDirectory()) {
    return { ok: false, configPath, error: '.superagent must be a directory' }
  }

  let realDir: string
  try {
    realDir = await realpath(superagentDir)
  } catch (err) {
    return {
      ok: false,
      configPath,
      error: formatLaunchFsError(err, '.superagent'),
    }
  }
  if (!isInsideRoot(realRoot, realDir)) {
    return { ok: false, configPath, error: '.superagent escapes workspace root' }
  }

  let fileStat: Awaited<ReturnType<typeof lstat>>
  try {
    fileStat = await lstat(configPath)
  } catch (err) {
    const code = (err as NodeJS.ErrnoException)?.code
    if (code === 'ENOENT' || code === 'ENOTDIR') {
      return { ok: true, configPath, dirExists: true, fileExists: false, realRoot }
    }
    return {
      ok: false,
      configPath,
      error: formatLaunchFsError(err, '.superagent/launch.json'),
    }
  }

  if (fileStat.isSymbolicLink()) {
    return { ok: false, configPath, error: '.superagent/launch.json must not be a symbolic link' }
  }
  if (!fileStat.isFile()) {
    return { ok: false, configPath, error: '.superagent/launch.json must be a regular file' }
  }

  let realFile: string
  try {
    realFile = await realpath(configPath)
  } catch (err) {
    return {
      ok: false,
      configPath,
      error: formatLaunchFsError(err, '.superagent/launch.json'),
    }
  }
  if (!isInsideRoot(realRoot, realFile)) {
    return { ok: false, configPath, error: '.superagent/launch.json escapes workspace root' }
  }

  return { ok: true, configPath, dirExists: true, fileExists: true, realRoot }
}

export async function validateLaunchConfig(
  raw: unknown,
  workspaceRoot: string,
): Promise<{ ok: true; config: LaunchConfigFile } | { ok: false; error: string }> {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return { ok: false, error: 'launch.json must be a JSON object' }
  }
  const obj = raw as Record<string, unknown>
  const version = obj.version === undefined ? 1 : obj.version
  if (version !== 1) {
    return { ok: false, error: 'launch.json version must be 1' }
  }
  const autoVerify = typeof obj.autoVerify === 'boolean' ? obj.autoVerify : true
  if (!Array.isArray(obj.servers)) {
    return { ok: false, error: 'launch.json servers must be an array' }
  }
  const root = resolve(workspaceRoot)
  const seenNames = new Set<string>()
  const servers: LaunchServerConfig[] = []

  for (let i = 0; i < obj.servers.length; i++) {
    const item = obj.servers[i]
    if (!item || typeof item !== 'object' || Array.isArray(item)) {
      return { ok: false, error: `servers[${i}] must be an object` }
    }
    const s = item as Record<string, unknown>
    const name = typeof s.name === 'string' ? s.name.trim() : ''
    if (!name || !VALID_SERVER_NAME_RE.test(name)) {
      return {
        ok: false,
        error: `servers[${i}].name must match ${VALID_SERVER_NAME_RE.source}`,
      }
    }
    if (seenNames.has(name)) {
      return { ok: false, error: `duplicate server name "${name}"` }
    }
    seenNames.add(name)

    const command = typeof s.command === 'string' ? s.command.trim() : ''
    if (!command) {
      return { ok: false, error: `servers[${i}].command must be a non-empty string` }
    }

    const rawCwd = typeof s.cwd === 'string' && s.cwd.trim() ? s.cwd.trim() : '.'
    const confinedCwd = await resolveConfinedCwd(root, rawCwd)
    if (!confinedCwd.ok) {
      return { ok: false, error: `servers[${i}].cwd ${confinedCwd.error}` }
    }
    const normCwd = confinedCwd.normCwd

    const port = s.port
    if (typeof port !== 'number' || !Number.isInteger(port) || port < 1 || port > 65535) {
      return { ok: false, error: `servers[${i}].port must be an integer between 1 and 65535` }
    }

    const rawUrl =
      typeof s.url === 'string' && s.url.trim() ? s.url.trim() : `http://localhost:${port}`
    if (!isLoopbackUrl(rawUrl)) {
      return {
        ok: false,
        error: `servers[${i}].url must be a loopback http(s) URL (localhost, 127.0.0.1, or [::1])`,
      }
    }

    let framework: LaunchFramework = 'custom'
    if (typeof s.framework === 'string' && ALLOWED_FRAMEWORKS.has(s.framework as LaunchFramework)) {
      framework = s.framework as LaunchFramework
    }

    let env: Record<string, string> | undefined
    if (s.env !== undefined) {
      if (!s.env || typeof s.env !== 'object' || Array.isArray(s.env)) {
        return { ok: false, error: `servers[${i}].env must be a string map` }
      }
      env = {}
      for (const [k, v] of Object.entries(s.env as Record<string, unknown>)) {
        if (typeof v !== 'string') {
          return { ok: false, error: `servers[${i}].env.${k} must be a string` }
        }
        env[k] = v
      }
    }

    const checkedReadyPath = validateReadyPath(s.readyPath, rawUrl, `servers[${i}].readyPath`)
    if (!checkedReadyPath.ok) {
      return checkedReadyPath
    }
    const readyPath = checkedReadyPath.readyPath
    const rawTimeout = s.readyTimeoutMs
    const readyTimeoutMs =
      typeof rawTimeout === 'number' && Number.isFinite(rawTimeout) && rawTimeout >= 500
        ? Math.min(Math.floor(rawTimeout), 120_000)
        : 30_000

    servers.push({
      name,
      framework,
      command,
      cwd: normCwd,
      port,
      url: rawUrl,
      ...(env && Object.keys(env).length > 0 ? { env } : {}),
      readyPath,
      readyTimeoutMs,
    })
  }

  return {
    ok: true,
    config: {
      version: 1,
      autoVerify,
      servers,
    },
  }
}

async function pathExists(targetPath: string): Promise<boolean> {
  try {
    await access(targetPath)
    return true
  } catch {
    return false
  }
}

export async function parseLaunchConfigText(
  rawText: string,
  workspaceRoot: string,
  configPath = launchConfigPathFor(workspaceRoot),
): Promise<
  | { exists: true; configPath: string; config: LaunchConfigFile }
  | { exists: true; configPath: string; error: string }
> {
  let raw: unknown
  try {
    raw = JSON.parse(rawText)
  } catch (err) {
    if (err instanceof SyntaxError) {
      return {
        exists: true,
        configPath,
        error: 'Invalid JSON syntax in .superagent/launch.json',
      }
    }
    return {
      exists: true,
      configPath,
      error: 'Failed to parse .superagent/launch.json',
    }
  }
  const validated = await validateLaunchConfig(raw, workspaceRoot)
  if (!validated.ok) return { exists: true, configPath, error: validated.error }
  return { exists: true, configPath, config: validated.config }
}

export async function readLaunchConfig(
  workspaceRoot: string,
): Promise<
  | { exists: false; configPath: string }
  | { exists: true; configPath: string; config: LaunchConfigFile }
  | { exists: true; configPath: string; error: string }
> {
  const check = await assertSafeLaunchConfigPath(workspaceRoot)
  if (!check.ok) {
    return { exists: true, configPath: check.configPath, error: check.error }
  }
  if (!check.fileExists) {
    return { exists: false, configPath: check.configPath }
  }
  const configPath = check.configPath
  const flags = constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0)
  let rawText: string
  let fh: Awaited<ReturnType<typeof open>> | undefined
  try {
    fh = await open(configPath, flags)
    rawText = await fh.readFile('utf8')
  } catch (err) {
    const code = (err as NodeJS.ErrnoException)?.code
    if (code === 'ENOENT' || code === 'ENOTDIR') {
      return { exists: false, configPath }
    }
    if (code === 'ELOOP') {
      return {
        exists: true,
        configPath,
        error: '.superagent/launch.json must not be a symbolic link',
      }
    }
    return {
      exists: true,
      configPath,
      error: formatLaunchFsError(err, '.superagent/launch.json'),
    }
  } finally {
    if (fh) {
      await fh.close().catch(() => {})
    }
  }
  return parseLaunchConfigText(rawText, workspaceRoot, configPath)
}

export async function writeLaunchConfig(
  workspaceRoot: string,
  config: LaunchConfigFile,
): Promise<
  { ok: true; configPath: string; config: LaunchConfigFile } | { ok: false; error: string }
> {
  const validated = await validateLaunchConfig(config, workspaceRoot)
  if (!validated.ok) return validated
  const preCheck = await assertSafeLaunchConfigPath(workspaceRoot)
  if (!preCheck.ok) {
    return { ok: false, error: preCheck.error }
  }
  if (!preCheck.dirExists) {
    await mkdir(join(resolve(workspaceRoot), '.superagent'), { recursive: true })
    const postCheck = await assertSafeLaunchConfigPath(workspaceRoot)
    if (!postCheck.ok) {
      return { ok: false, error: postCheck.error }
    }
  }
  const configPath = preCheck.configPath
  const flags =
    constants.O_WRONLY | constants.O_CREAT | constants.O_TRUNC | (constants.O_NOFOLLOW ?? 0)
  let fh: Awaited<ReturnType<typeof open>> | undefined
  try {
    fh = await open(configPath, flags, 0o644)
    await fh.writeFile(`${JSON.stringify(validated.config, null, 2)}\n`, 'utf8')
  } catch (err) {
    const code = (err as NodeJS.ErrnoException)?.code
    if (code === 'ELOOP') {
      return { ok: false, error: '.superagent/launch.json must not be a symbolic link' }
    }
    return { ok: false, error: formatLaunchFsError(err, '.superagent/launch.json') }
  } finally {
    if (fh) {
      await fh.close().catch(() => {})
    }
  }
  return { ok: true, configPath, config: validated.config }
}

function extractPortFromCommand(cmd: string): number | undefined {
  const m =
    cmd.match(/(?:--port|--web-port|-p)\s*[=\s]\s*(\d{2,5})\b/) ?? cmd.match(/\bPORT=(\d{2,5})\b/)
  if (!m) return undefined
  const n = Number(m[1])
  return Number.isInteger(n) && n >= 1 && n <= 65535 ? n : undefined
}

async function detectPackageManagerRun(dir: string, script: string): Promise<string> {
  const [hasPnpm, hasYarn, hasBunB, hasBun] = await Promise.all([
    pathExists(join(dir, 'pnpm-lock.yaml')),
    pathExists(join(dir, 'yarn.lock')),
    pathExists(join(dir, 'bun.lockb')),
    pathExists(join(dir, 'bun.lock')),
  ])
  if (hasPnpm) return `pnpm run ${script}`
  if (hasYarn) return `yarn ${script}`
  if (hasBunB || hasBun) {
    return `bun run ${script}`
  }
  return `npm run ${script}`
}

async function detectInDirectory(
  workspaceRoot: string,
  dir: string,
  preferredName?: string,
): Promise<DetectedLaunchServer | null> {
  const relCwd = relative(workspaceRoot, dir) || '.'
  const fallbackName =
    preferredName ?? (relCwd === '.' ? 'web' : basename(dir).replace(/[^a-zA-Z0-9._-]/g, '-'))

  // 1. package.json (Vite, Next.js, Nuxt, Astro, Svelte, CRA, generic Node)
  const pkgPath = join(dir, 'package.json')
  try {
    const pkg = JSON.parse(await readFile(pkgPath, 'utf8')) as {
      scripts?: Record<string, string>
      dependencies?: Record<string, string>
      devDependencies?: Record<string, string>
    }
    const scripts = pkg.scripts ?? {}
    const deps = { ...(pkg.dependencies ?? {}), ...(pkg.devDependencies ?? {}) }
    const devScript = scripts.dev ?? scripts.start ?? scripts.serve
    const scriptName = scripts.dev
      ? 'dev'
      : scripts.start
        ? 'start'
        : scripts.serve
          ? 'serve'
          : null

    if (scriptName && devScript) {
      const parsedPort = extractPortFromCommand(devScript)
      const command = await detectPackageManagerRun(dir, scriptName)
      if ('vite' in deps || /\bvite\b/.test(devScript)) {
        const port = parsedPort ?? 5173
        return {
          name: fallbackName,
          framework: 'vite',
          command,
          cwd: relCwd,
          port,
          url: `http://localhost:${port}`,
          readyPath: '/',
          reason: `Detected Vite in ${relCwd === '.' ? 'package.json' : `${relCwd}/package.json`}`,
        }
      }
      if ('next' in deps || /\bnext\b/.test(devScript)) {
        const port = parsedPort ?? 3000
        return {
          name: fallbackName,
          framework: 'nextjs',
          command,
          cwd: relCwd,
          port,
          url: `http://localhost:${port}`,
          readyPath: '/',
          reason: `Detected Next.js in ${relCwd === '.' ? 'package.json' : `${relCwd}/package.json`}`,
        }
      }
      if ('nuxt' in deps || /\bnuxt\b/.test(devScript)) {
        const port = parsedPort ?? 3000
        return {
          name: fallbackName,
          framework: 'nuxt',
          command,
          cwd: relCwd,
          port,
          url: `http://localhost:${port}`,
          readyPath: '/',
          reason: `Detected Nuxt in ${relCwd === '.' ? 'package.json' : `${relCwd}/package.json`}`,
        }
      }
      if ('astro' in deps || /\bastro\b/.test(devScript)) {
        const port = parsedPort ?? 4321
        return {
          name: fallbackName,
          framework: 'astro',
          command,
          cwd: relCwd,
          port,
          url: `http://localhost:${port}`,
          readyPath: '/',
          reason: `Detected Astro in ${relCwd === '.' ? 'package.json' : `${relCwd}/package.json`}`,
        }
      }
      if ('@sveltejs/kit' in deps || 'svelte' in deps) {
        const port = parsedPort ?? 5173
        return {
          name: fallbackName,
          framework: 'svelte',
          command,
          cwd: relCwd,
          port,
          url: `http://localhost:${port}`,
          readyPath: '/',
          reason: `Detected Svelte in ${relCwd === '.' ? 'package.json' : `${relCwd}/package.json`}`,
        }
      }
      if ('react-scripts' in deps) {
        const port = parsedPort ?? 3000
        return {
          name: fallbackName,
          framework: 'cra',
          command,
          cwd: relCwd,
          port,
          url: `http://localhost:${port}`,
          readyPath: '/',
          reason: `Detected Create React App in ${relCwd === '.' ? 'package.json' : `${relCwd}/package.json`}`,
        }
      }
      // Generic Node server (express, fastify, hono, koa, or dev/start script)
      const isApi =
        preferredName === 'api' ||
        preferredName === 'server' ||
        fallbackName === 'api' ||
        fallbackName === 'server' ||
        'express' in deps ||
        'fastify' in deps ||
        'hono' in deps ||
        'koa' in deps
      const port = parsedPort ?? (isApi ? 8080 : 3000)
      return {
        name: isApi && relCwd === '.' ? 'api' : fallbackName,
        framework: 'node',
        command,
        cwd: relCwd,
        port,
        url: `http://localhost:${port}`,
        readyPath: '/',
        reason: `Detected Node "${scriptName}" script in ${relCwd === '.' ? 'package.json' : `${relCwd}/package.json`}`,
      }
    }
  } catch {
    // Ignore missing or invalid package.json
  }

  // 2. pubspec.yaml + web/ (Flutter Web)
  const pubspecPath = join(dir, 'pubspec.yaml')
  try {
    const [pubspec, hasWebDir] = await Promise.all([
      readFile(pubspecPath, 'utf8'),
      pathExists(join(dir, 'web')),
    ])
    if (hasWebDir && /\bflutter\s*:/.test(pubspec)) {
      const port = 8080
      return {
        name:
          preferredName ??
          (relCwd === '.' ? 'web' : basename(dir).replace(/[^a-zA-Z0-9._-]/g, '-')),
        framework: 'flutter',
        command: `flutter run -d web-server --web-hostname 127.0.0.1 --web-port ${port}`,
        cwd: relCwd,
        port,
        url: `http://127.0.0.1:${port}`,
        readyPath: '/',
        reason: `Detected Flutter Web project in ${relCwd === '.' ? 'pubspec.yaml' : `${relCwd}/pubspec.yaml`}`,
      }
    }
  } catch {
    // Ignore missing or unreadable pubspec.yaml
  }

  return null
}

const SUBDIR_CANDIDATES: ReadonlyArray<{ rel: string; name: string }> = [
  { rel: 'web', name: 'web' },
  { rel: 'frontend', name: 'web' },
  { rel: 'client', name: 'web' },
  { rel: 'app', name: 'web' },
  { rel: 'api', name: 'api' },
  { rel: 'server', name: 'api' },
  { rel: 'backend', name: 'api' },
  { rel: 'clients/gui', name: 'gui' },
]

const MONOREPO_ROOT_DIRS = ['apps', 'packages', 'services'] as const
const IGNORED_SCAN_DIRS = new Set(['node_modules', '.git', 'build', 'dist'])
const MAX_MONOREPO_CANDIDATES_PER_ROOT = 32
const MAX_MONOREPO_CANDIDATES = 64
const DETECT_SCAN_CONCURRENCY = 8

async function listMonorepoCandidates(
  root: string,
  realRoot: string,
): Promise<Array<{ dir: string; preferredName?: string }>> {
  const perRoot = await Promise.all(
    MONOREPO_ROOT_DIRS.map(async (parentRel) => {
      const parentDir = join(root, parentRel)
      try {
        const parentStat = await lstat(parentDir)
        if (parentStat.isSymbolicLink() || !parentStat.isDirectory()) return []
        const realParent = await realpath(parentDir)
        if (!isInsideRoot(realRoot, realParent)) return []

        const entries = await readdir(parentDir, { withFileTypes: true })
        entries.sort((a, b) => a.name.localeCompare(b.name))
        const found: Array<{ dir: string; preferredName?: string }> = []
        for (const entry of entries) {
          if (found.length >= MAX_MONOREPO_CANDIDATES_PER_ROOT) break
          if (!entry.isDirectory() || entry.isSymbolicLink()) continue
          if (IGNORED_SCAN_DIRS.has(entry.name)) continue
          found.push({ dir: join(parentDir, entry.name) })
        }
        return found
      } catch {
        return []
      }
    }),
  )
  return perRoot.flat().slice(0, MAX_MONOREPO_CANDIDATES)
}

async function mapWithConcurrency<T, R>(
  items: readonly T[],
  limit: number,
  worker: (item: T) => Promise<R>,
): Promise<R[]> {
  const results = new Array<R>(items.length)
  let nextIndex = 0
  const runWorker = async () => {
    while (nextIndex < items.length) {
      const idx = nextIndex++
      results[idx] = await worker(items[idx]!)
    }
  }
  const workerCount = Math.min(limit, items.length)
  await Promise.all(Array.from({ length: workerCount }, () => runWorker()))
  return results
}

/**
 * Inspects a workspace root, common subdirectories, and bounded depth-2 monorepo
 * directories (`apps/*`, `packages/*`, `services/*`) to propose `.superagent/launch.json`
 * dev-server entries. Deduplicates directories, names, and ports.
 */
export async function detectLaunchServers(workspaceRoot: string): Promise<DetectedLaunchServer[]> {
  const root = resolve(workspaceRoot)
  let realRoot: string
  try {
    realRoot = await realpath(root)
  } catch {
    return []
  }

  const results: DetectedLaunchServer[] = []
  const usedNames = new Set<string>()
  const usedPorts = new Set<number>()

  const pushUnique = (entry: DetectedLaunchServer | null) => {
    if (!entry) return
    let name = entry.name
    let idx = 2
    while (usedNames.has(name)) {
      name = `${entry.name}-${idx++}`
    }
    let port = entry.port
    while (usedPorts.has(port)) {
      port++
    }
    const url = entry.url.replace(`:${entry.port}`, `:${port}`)
    usedNames.add(name)
    usedPorts.add(port)
    results.push({ ...entry, name, port, url })
  }

  const monorepoCandidates = await listMonorepoCandidates(root, realRoot)
  const seenDirs = new Set<string>([root])
  const targets: Array<{ dir: string; preferredName?: string }> = [{ dir: root }]

  for (const cand of SUBDIR_CANDIDATES) {
    const dir = resolve(root, cand.rel)
    if (seenDirs.has(dir)) continue
    seenDirs.add(dir)
    targets.push({ dir, preferredName: cand.name })
  }
  for (const cand of monorepoCandidates) {
    const dir = resolve(cand.dir)
    if (seenDirs.has(dir)) continue
    seenDirs.add(dir)
    targets.push({ dir, preferredName: cand.preferredName })
  }

  const candidateEntries = await mapWithConcurrency(
    targets,
    DETECT_SCAN_CONCURRENCY,
    async (target) => {
      if (target.dir !== root) {
        const confined = await resolveConfinedCwd(root, relative(root, target.dir), {
          requireExisting: true,
        })
        if (!confined.ok) return null
      }
      return detectInDirectory(root, target.dir, target.preferredName)
    },
  )

  for (const entry of candidateEntries) {
    pushUnique(entry)
  }

  return results
}
