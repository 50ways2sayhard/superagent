// Auto-detects common web frameworks (Vite, Next.js, Flutter Web, Node) from project
// manifests and proposes `.superagent/launch.json` server entries.
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import {
  defaultServerUrl,
  type DetectedServerCandidate,
  type LaunchJsonConfig,
  type LaunchServerEntry,
} from '../../protocol/preview.ts'

interface PackageJsonShape {
  name?: string
  scripts?: Record<string, string>
  dependencies?: Record<string, string>
  devDependencies?: Record<string, string>
}

function detectPackageManager(dir: string): 'pnpm' | 'yarn' | 'bun' | 'npm' {
  if (existsSync(join(dir, 'pnpm-lock.yaml'))) return 'pnpm'
  if (existsSync(join(dir, 'yarn.lock'))) return 'yarn'
  if (existsSync(join(dir, 'bun.lockb')) || existsSync(join(dir, 'bun.lock'))) return 'bun'
  return 'npm'
}

function runScriptCmd(pm: 'pnpm' | 'yarn' | 'bun' | 'npm', script: string): string {
  if (pm === 'yarn') return `yarn ${script}`
  if (pm === 'pnpm') return `pnpm ${script}`
  if (pm === 'bun') return `bun run ${script}`
  return `npm run ${script}`
}

function extractPortFromCommand(cmd: string): number | null {
  const match = cmd.match(/(?:--port|-p|--web-port)\s*[=\s]\s*(\d{2,5})\b/)
  if (!match) return null
  const port = Number(match[1])
  return Number.isInteger(port) && port >= 1 && port <= 65535 ? port : null
}

function detectFromPackageJson(
  dir: string,
  relCwd: string,
  usedNames: Set<string>,
  usedPorts: Set<number>,
): DetectedServerCandidate[] {
  const pkgPath = join(dir, 'package.json')
  if (!existsSync(pkgPath)) return []
  let pkg: PackageJsonShape
  try {
    pkg = JSON.parse(readFileSync(pkgPath, 'utf8')) as PackageJsonShape
  } catch {
    return []
  }

  const scripts = pkg.scripts ?? {}
  const deps = { ...pkg.dependencies, ...pkg.devDependencies }
  const pm = detectPackageManager(dir)
  const out: DetectedServerCandidate[] = []

  const pickName = (base: string): string => {
    if (!usedNames.has(base)) {
      usedNames.add(base)
      return base
    }
    let idx = 2
    while (usedNames.has(`${base}-${idx}`)) idx++
    const next = `${base}-${idx}`
    usedNames.add(next)
    return next
  }

  const pickPort = (preferred: number): number => {
    let p = preferred
    while (usedPorts.has(p) && p < 65535) p++
    usedPorts.add(p)
    return p
  }

  const devScript = scripts.dev
  const startScript = scripts.start
  const serveScript = scripts.serve

  // 1. Vite
  if (deps.vite || (devScript && /\bvite\b/.test(devScript))) {
    const scriptName = devScript ? 'dev' : startScript ? 'start' : 'dev'
    const rawCmd = scripts[scriptName] ?? ''
    const port = pickPort(extractPortFromCommand(rawCmd) ?? 5173)
    out.push({
      name: pickName('web'),
      command: runScriptCmd(pm, scriptName),
      ...(relCwd !== '.' ? { cwd: relCwd } : {}),
      port,
      url: defaultServerUrl(port),
      framework: 'Vite',
      readiness: { path: '/', timeoutMs: 15_000, intervalMs: 250 },
      source: relCwd === '.' ? 'package.json' : `${relCwd}/package.json`,
      reason: `Detected Vite project with "${scriptName}" script`,
    })
    return out
  }

  // 2. Next.js
  if (deps.next || (devScript && /\bnext\s+dev\b/.test(devScript))) {
    const scriptName = devScript ? 'dev' : startScript ? 'start' : 'dev'
    const rawCmd = scripts[scriptName] ?? ''
    const port = pickPort(extractPortFromCommand(rawCmd) ?? 3000)
    out.push({
      name: pickName('web'),
      command: runScriptCmd(pm, scriptName),
      ...(relCwd !== '.' ? { cwd: relCwd } : {}),
      port,
      url: defaultServerUrl(port),
      framework: 'Next.js',
      readiness: { path: '/', timeoutMs: 20_000, intervalMs: 300 },
      source: relCwd === '.' ? 'package.json' : `${relCwd}/package.json`,
      reason: `Detected Next.js project with "${scriptName}" script`,
    })
    return out
  }

  // 3. Generic web frameworks (Astro / Nuxt / SvelteKit / CRA / Remix)
  const webFramework = deps.astro
    ? { label: 'Astro', port: 4321 }
    : deps.nuxt
      ? { label: 'Nuxt', port: 3000 }
      : deps['@sveltejs/kit']
        ? { label: 'SvelteKit', port: 5173 }
        : deps['react-scripts']
          ? { label: 'React', port: 3000 }
          : null

  if (webFramework && (devScript || startScript)) {
    const scriptName = devScript ? 'dev' : 'start'
    const rawCmd = scripts[scriptName] ?? ''
    const port = pickPort(extractPortFromCommand(rawCmd) ?? webFramework.port)
    out.push({
      name: pickName('web'),
      command: runScriptCmd(pm, scriptName),
      ...(relCwd !== '.' ? { cwd: relCwd } : {}),
      port,
      url: defaultServerUrl(port),
      framework: webFramework.label,
      readiness: { path: '/', timeoutMs: 20_000, intervalMs: 300 },
      source: relCwd === '.' ? 'package.json' : `${relCwd}/package.json`,
      reason: `Detected ${webFramework.label} project with "${scriptName}" script`,
    })
    return out
  }

  // 4. Generic Node server (`dev` / `start` / `serve`)
  const nodeScriptName = devScript ? 'dev' : startScript ? 'start' : serveScript ? 'serve' : null
  if (nodeScriptName) {
    const rawCmd = scripts[nodeScriptName] ?? ''
    const isApi = Boolean(
      deps.express || deps.fastify || deps.hono || deps.koa || deps['@nestjs/core'],
    )
    const defaultPort = isApi ? 8080 : 3000
    const port = pickPort(extractPortFromCommand(rawCmd) ?? defaultPort)
    out.push({
      name: pickName(isApi ? 'api' : 'app'),
      command: runScriptCmd(pm, nodeScriptName),
      ...(relCwd !== '.' ? { cwd: relCwd } : {}),
      port,
      url: defaultServerUrl(port),
      framework: 'Node',
      readiness: { path: '/', timeoutMs: 15_000, intervalMs: 250 },
      source: relCwd === '.' ? 'package.json' : `${relCwd}/package.json`,
      reason: `Detected Node.js "${nodeScriptName}" script`,
    })
  }

  return out
}

function detectFromPubspecYaml(
  dir: string,
  relCwd: string,
  usedNames: Set<string>,
  usedPorts: Set<number>,
): DetectedServerCandidate[] {
  const pubspecPath = join(dir, 'pubspec.yaml')
  if (!existsSync(pubspecPath)) return []
  let content = ''
  try {
    content = readFileSync(pubspecPath, 'utf8')
  } catch {
    return []
  }
  if (!/\bflutter\s*:/m.test(content)) return []
  // Check for web/ directory or flutter_web hints
  if (!existsSync(join(dir, 'web'))) return []

  let name = 'flutter-web'
  if (usedNames.has(name)) {
    let idx = 2
    while (usedNames.has(`${name}-${idx}`)) idx++
    name = `${name}-${idx}`
  }
  usedNames.add(name)

  let port = 8080
  while (usedPorts.has(port) && port < 65535) port++
  usedPorts.add(port)

  return [
    {
      name,
      command: `flutter run -d web-server --web-hostname 127.0.0.1 --web-port ${port}`,
      ...(relCwd !== '.' ? { cwd: relCwd } : {}),
      port,
      url: `http://127.0.0.1:${port}`,
      framework: 'Flutter Web',
      readiness: { path: '/', timeoutMs: 45_000, intervalMs: 500 },
      source: relCwd === '.' ? 'pubspec.yaml' : `${relCwd}/pubspec.yaml`,
      reason: 'Detected Flutter Web project (pubspec.yaml + web/)',
    },
  ]
}

const SUBDIR_SCAN_CANDIDATES = [
  'web',
  'frontend',
  'client',
  'app',
  'apps/web',
  'clients/gui',
  'api',
  'server',
  'backend',
]

export function detectProjectServers(rootPath: string): {
  candidates: DetectedServerCandidate[]
  proposedConfig: LaunchJsonConfig
} {
  const usedNames = new Set<string>()
  const usedPorts = new Set<number>()
  const candidates: DetectedServerCandidate[] = []

  // Root-level manifests
  candidates.push(...detectFromPackageJson(rootPath, '.', usedNames, usedPorts))
  candidates.push(...detectFromPubspecYaml(rootPath, '.', usedNames, usedPorts))

  // Common monorepo subdirectories
  for (const sub of SUBDIR_SCAN_CANDIDATES) {
    const subDir = join(rootPath, sub)
    if (!existsSync(subDir)) continue
    candidates.push(...detectFromPackageJson(subDir, sub, usedNames, usedPorts))
    candidates.push(...detectFromPubspecYaml(subDir, sub, usedNames, usedPorts))
  }

  const servers: LaunchServerEntry[] = candidates.map(
    ({ source: _source, reason: _reason, ...entry }) => entry,
  )
  return {
    candidates,
    proposedConfig: {
      version: 1,
      servers,
    },
  }
}
