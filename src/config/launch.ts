// `.superagent/launch.json` schema parser, validator, writer, and zero-config
// web framework auto-detector (Vite, Next.js, Flutter Web, Node, Astro, Nuxt, Svelte, CRA).
import { access, mkdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join, relative, resolve, sep } from 'node:path'
import {
  isLoopbackUrl,
  type DetectedLaunchServer,
  type LaunchConfigFile,
  type LaunchFramework,
  type LaunchServerConfig,
} from '../protocol/preview.ts'

export const LAUNCH_CONFIG_REL_PATH = '.superagent/launch.json'
const VALID_SERVER_NAME_RE = /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$/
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
  return rel === '' || (!rel.startsWith('..') && rel !== '..' && !rel.startsWith(sep))
}

function hasAsciiControlChar(value: string): boolean {
  for (let i = 0; i < value.length; i++) {
    const code = value.charCodeAt(i)
    if (code <= 0x1f || code === 0x7f) return true
  }
  return false
}

export function validateLaunchConfig(
  raw: unknown,
  workspaceRoot: string,
): { ok: true; config: LaunchConfigFile } | { ok: false; error: string } {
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
    const resolvedCwd = resolve(root, rawCwd)
    if (!isInsideRoot(root, resolvedCwd)) {
      return { ok: false, error: `servers[${i}].cwd escapes workspace root` }
    }
    const normCwd = relative(root, resolvedCwd) || '.'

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

    if (typeof s.readyPath === 'string' && hasAsciiControlChar(s.readyPath)) {
      return {
        ok: false,
        error: `servers[${i}].readyPath must not contain ASCII control characters`,
      }
    }
    const rawReadyPath = typeof s.readyPath === 'string' ? s.readyPath.trim() : ''
    const readyPath = rawReadyPath
      ? rawReadyPath.startsWith('/')
        ? rawReadyPath
        : `/${rawReadyPath}`
      : '/'
    if (readyPath.startsWith('//') || readyPath.includes('\\') || hasAsciiControlChar(readyPath)) {
      return {
        ok: false,
        error: `servers[${i}].readyPath must be a same-origin relative path`,
      }
    }
    try {
      const base = new URL(rawUrl)
      const resolved = new URL(readyPath, base)
      if (resolved.origin !== base.origin || !isLoopbackUrl(resolved.toString())) {
        return {
          ok: false,
          error: `servers[${i}].readyPath must resolve to the same loopback origin as servers[${i}].url`,
        }
      }
    } catch {
      return {
        ok: false,
        error: `servers[${i}].readyPath must be a valid relative path`,
      }
    }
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

export function parseLaunchConfigText(
  rawText: string,
  workspaceRoot: string,
  configPath = launchConfigPathFor(workspaceRoot),
):
  | { exists: true; configPath: string; config: LaunchConfigFile }
  | { exists: true; configPath: string; error: string } {
  try {
    const raw = JSON.parse(rawText)
    const validated = validateLaunchConfig(raw, workspaceRoot)
    if (!validated.ok) return { exists: true, configPath, error: validated.error }
    return { exists: true, configPath, config: validated.config }
  } catch (err) {
    return {
      exists: true,
      configPath,
      error: err instanceof Error ? err.message : String(err),
    }
  }
}

export async function readLaunchConfig(
  workspaceRoot: string,
): Promise<
  | { exists: false; configPath: string }
  | { exists: true; configPath: string; config: LaunchConfigFile }
  | { exists: true; configPath: string; error: string }
> {
  const configPath = launchConfigPathFor(workspaceRoot)
  let rawText: string
  try {
    rawText = await readFile(configPath, 'utf8')
  } catch (err) {
    const code = (err as NodeJS.ErrnoException)?.code
    if (code === 'ENOENT' || code === 'ENOTDIR') {
      return { exists: false, configPath }
    }
    return {
      exists: true,
      configPath,
      error: err instanceof Error ? err.message : String(err),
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
  const validated = validateLaunchConfig(config, workspaceRoot)
  if (!validated.ok) return validated
  const configPath = launchConfigPathFor(workspaceRoot)
  await mkdir(join(resolve(workspaceRoot), '.superagent'), { recursive: true })
  await writeFile(configPath, `${JSON.stringify(validated.config, null, 2)}\n`, 'utf8')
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

/**
 * Inspects a workspace root and common subdirectories to propose `.superagent/launch.json`
 * dev-server entries. Deduplicates names and ports.
 */
export async function detectLaunchServers(workspaceRoot: string): Promise<DetectedLaunchServer[]> {
  const root = resolve(workspaceRoot)
  if (!(await pathExists(root))) return []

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

  const candidateEntries = await Promise.all([
    detectInDirectory(root, root),
    ...SUBDIR_CANDIDATES.map(async (cand) => {
      const dir = join(root, cand.rel)
      if (!(await pathExists(dir))) return null
      return detectInDirectory(root, dir, cand.name)
    }),
  ])

  for (const entry of candidateEntries) {
    pushUnique(entry)
  }

  return results
}
