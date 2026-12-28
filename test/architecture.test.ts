// Guards the module boundaries (ADR-0001 + SQL zero-leak):
// - Top-level `src/` layering (`protocol`, `domain`, `config`, `hub`, `adapters`, `api`, `server`)
// - Zero runtime `adapters -> hub` imports (type-only ports allowed)
// - `clients/cli/` isolation (`clients/cli/commands/serve.ts` is the sole bridge to `src/server`)
// - Zero `node:http` / `node:https` in `src/hub/`
// - Zero direct SQLite (`node:sqlite`, `.prepare(`, `.exec(`) outside `src/hub/store/db.ts` and `src/hub/repos/`
// - Zero direct `src/hub/repos/` imports in `src/api/`
// - `src/hub/repos/` unidirectional guard (no runtime imports from non-persistence hub modules)
// - Every file under `src/hub/` lives in an allowed layer subdirectory (except `hub.ts`)
// - `src/adapters/sessions/` files live in `shared/`, `main/`, `role/`, or `plan/` and respect internal DAG
// - `src/hub/` internal layers strictly depend downward (`shared` <- `repos`/`store` <- `services` <- `engine` <- `inspect` <- `orchestration` <- `control` <- `session` <- `hub.ts`)
// - `src/` has zero circular runtime imports
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { dirname, join, relative, resolve } from 'node:path'

const ROOT = resolve(import.meta.dirname, '..')
const SRC = resolve(ROOT, 'src')
const CLI = resolve(ROOT, 'clients/cli')

// Top-level `src/` module -> modules it may import (besides itself)
const ALLOWED: Record<string, string[]> = {
  protocol: [],
  domain: [],
  config: ['protocol', 'domain'],
  hub: ['domain', 'protocol', 'config'],
  adapters: ['domain', 'protocol', 'config', 'hub'],
  api: ['hub', 'config', 'domain', 'protocol', 'adapters'],
  server: ['hub', 'adapters', 'api', 'config', 'domain', 'protocol'],
}

// `clients/cli/` allowed `src/` modules
const ALLOWED_CLI_SRC_MODULES = new Set(['protocol', 'config', 'adapters'])
const CLI_EXCEPTIONS: Record<string, string[]> = {
  // `superagent serve` is the server launcher, not a client of it.
  'commands/serve.ts': ['server'],
}

function files(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const p = join(dir, name)
    return statSync(p).isDirectory() ? files(p) : p.endsWith('.ts') ? [p] : []
  })
}

interface ParsedImport {
  spec: string
  typeOnly: boolean
}

function extractRelativeImports(source: string): ParsedImport[] {
  const out: ParsedImport[] = []
  // Static `import ... from '...'` and `export ... from '...'` (single statement only, never spanning across statements)
  for (const m of source.matchAll(
    /^\s*(import|export)\s+(type\s+)?(?:\{[^}]*\}|\*\s+as\s+\w+|[^;\n{}]+?)\s+from\s+['"](\.[^'"]+)['"]/gm,
  )) {
    const isType = Boolean(m[2])
    out.push({ spec: m[3], typeOnly: isType })
  }
  // Bare relative `import '...'`
  for (const m of source.matchAll(/^\s*import\s+['"](\.[^'"]+)['"]/gm)) {
    out.push({ spec: m[1], typeOnly: false })
  }
  // Dynamic `import('...')`
  for (const m of source.matchAll(/\bimport\(\s*['"](\.[^'"]+)['"]\s*\)/g)) {
    out.push({ spec: m[1], typeOnly: false })
  }
  return out
}

const moduleOfSrc = (file: string) => relative(SRC, file).split('/')[0]

const isPersistenceFile = (rel: string) => rel === 'hub/store/db.ts' || rel.startsWith('hub/repos/')

function hasDirectSqlUsage(content: string): boolean {
  return (
    /from ['"]node:sqlite['"]/.test(content) ||
    /\.prepare\(/.test(content) ||
    /(?:^|[^\w$])(?:db|this\.c\.db|c\.db)\.exec\(/.test(content)
  )
}

function isAllowedRepoRuntimeTarget(relTarget: string): boolean {
  return (
    relTarget === 'hub/store/db.ts' ||
    relTarget.startsWith('hub/repos/') ||
    relTarget.startsWith('domain/') ||
    relTarget.startsWith('protocol/') ||
    relTarget.startsWith('config/')
  )
}

test('src/ top-level modules only import what their boundary allows', () => {
  const violations: string[] = []
  for (const file of files(SRC)) {
    const from = moduleOfSrc(file)
    assert.ok(from in ALLOWED, `unknown module ${from} (${relative(SRC, file)}); add it to ALLOWED`)
    for (const imp of extractRelativeImports(readFileSync(file, 'utf8'))) {
      const target = resolve(dirname(file), imp.spec)
      if (!target.startsWith(SRC + '/')) continue
      const to = moduleOfSrc(target)
      if (to !== from && !ALLOWED[from].includes(to)) {
        violations.push(`${relative(SRC, file)} -> ${imp.spec}`)
      }
      if (from === 'adapters' && to === 'hub' && !imp.typeOnly) {
        violations.push(
          `runtime adapters->hub import forbidden: ${relative(SRC, file)} -> ${imp.spec}`,
        )
      }
    }
  }
  assert.deepEqual(violations, [])
})

test('clients/cli/ only imports allowed src/ modules (serve.ts sole server exception)', () => {
  const violations: string[] = []
  for (const file of files(CLI)) {
    const relCli = relative(CLI, file)
    for (const imp of extractRelativeImports(readFileSync(file, 'utf8'))) {
      const target = resolve(dirname(file), imp.spec)
      if (!target.startsWith(SRC + '/')) continue
      const to = moduleOfSrc(target)
      if (!ALLOWED_CLI_SRC_MODULES.has(to) && !CLI_EXCEPTIONS[relCli]?.includes(to)) {
        violations.push(`clients/cli/${relCli} -> ${imp.spec}`)
      }
    }
  }
  assert.deepEqual(violations, [])
})

test('src/hub/ never imports node:http or node:https', () => {
  const violations: string[] = []
  for (const file of files(join(SRC, 'hub'))) {
    const src = readFileSync(file, 'utf8')
    if (/from\s+['"]node:https?['"]|\bimport\(\s*['"]node:https?['"]\s*\)/.test(src)) {
      violations.push(relative(SRC, file))
    }
  }
  assert.deepEqual(violations, [])
})

test('SQLite queries stay encapsulated inside hub/store/db.ts and hub/repos/', () => {
  const violations: string[] = []
  for (const file of files(SRC)) {
    const rel = relative(SRC, file)
    if (isPersistenceFile(rel)) continue
    if (hasDirectSqlUsage(readFileSync(file, 'utf8'))) {
      violations.push(rel)
    }
  }
  assert.deepEqual(
    violations,
    [],
    'files outside hub/store/db.ts and hub/repos/ must not import node:sqlite or execute raw SQL',
  )
})

test('src/api/ never imports src/hub/repos/ directly', () => {
  const violations: string[] = []
  for (const file of files(join(SRC, 'api'))) {
    for (const imp of extractRelativeImports(readFileSync(file, 'utf8'))) {
      const target = resolve(dirname(file), imp.spec)
      if (!target.startsWith(SRC + '/')) continue
      const relTarget = relative(SRC, target)
      if (relTarget.startsWith('hub/repos/')) {
        violations.push(`${relative(SRC, file)} -> ${imp.spec}`)
      }
    }
  }
  assert.deepEqual(violations, [])
})

test('hub/repos/ has no runtime imports from non-persistence hub modules', () => {
  const repoDir = join(SRC, 'hub/repos')
  const violations: string[] = []
  for (const file of files(repoDir)) {
    const rel = relative(SRC, file)
    for (const imp of extractRelativeImports(readFileSync(file, 'utf8'))) {
      if (imp.typeOnly) continue
      const target = resolve(dirname(file), imp.spec)
      if (!target.startsWith(SRC + '/')) continue
      const targetRel = relative(SRC, target)
      if (!isAllowedRepoRuntimeTarget(targetRel)) {
        violations.push(`${rel} -> ${imp.spec} (${targetRel})`)
      }
    }
  }
  assert.deepEqual(violations, [])
})

test('every file under src/hub/ lives in an allowed layer subdirectory (except hub.ts)', () => {
  const HUB = join(SRC, 'hub')
  const ALLOWED_HUB_SUBDIRS = new Set([
    'shared',
    'repos',
    'store',
    'services',
    'engine',
    'inspect',
    'orchestration',
    'control',
    'session',
  ])
  const violations: string[] = []
  for (const file of files(HUB)) {
    const rel = relative(HUB, file)
    if (rel === 'hub.ts') continue
    const parts = rel.split('/')
    if (parts.length < 2 || !ALLOWED_HUB_SUBDIRS.has(parts[0])) {
      violations.push(rel)
    }
  }
  assert.deepEqual(violations, [])
})

test('src/adapters/sessions/ files live in shared/, main/, role/, or plan/ and respect internal DAG', () => {
  const SESSIONS = join(SRC, 'adapters/sessions')
  const ALLOWED_SUBDIRS = new Set(['shared', 'main', 'role', 'plan'])
  const FORBIDDEN_RUNTIME: Record<string, Set<string>> = {
    shared: new Set(['main', 'role', 'plan']),
    main: new Set(['role', 'plan']),
    role: new Set(['plan']),
    plan: new Set(['role']),
  }
  const violations: string[] = []
  for (const file of files(SESSIONS)) {
    const rel = relative(SESSIONS, file)
    const parts = rel.split('/')
    if (parts.length < 2 || !ALLOWED_SUBDIRS.has(parts[0])) {
      violations.push(`invalid placement: adapters/sessions/${rel}`)
      continue
    }
    const fromArea = parts[0]
    const forbidden = FORBIDDEN_RUNTIME[fromArea]
    if (!forbidden) continue
    for (const imp of extractRelativeImports(readFileSync(file, 'utf8'))) {
      if (imp.typeOnly) continue
      const target = resolve(dirname(file), imp.spec)
      if (!target.startsWith(SESSIONS + '/')) continue
      const toArea = relative(SESSIONS, target).split('/')[0]
      if (forbidden.has(toArea)) {
        violations.push(`adapters/sessions/${rel} (${fromArea}) -> ${imp.spec} (${toArea})`)
      }
    }
  }
  assert.deepEqual(violations, [])
})

test('src/hub/ internal layers strictly depend downward', () => {
  const HUB = join(SRC, 'hub')
  const hubArea = (file: string): string => {
    const rel = relative(HUB, file)
    if (rel === 'engine/eval.ts') return 'engine:eval'
    if (rel === 'hub.ts') return 'hub.ts'
    return rel.split('/')[0]
  }

  const FORBIDDEN_RUNTIME: Record<string, Set<string>> = {
    shared: new Set([
      'repos',
      'store',
      'services',
      'engine',
      'engine:eval',
      'inspect',
      'orchestration',
      'control',
      'session',
      'hub.ts',
    ]),
    store: new Set([
      'services',
      'engine',
      'engine:eval',
      'inspect',
      'orchestration',
      'control',
      'session',
      'hub.ts',
    ]),
    services: new Set([
      'engine',
      'engine:eval',
      'inspect',
      'orchestration',
      'control',
      'session',
      'hub.ts',
    ]),
    engine: new Set(['inspect', 'orchestration', 'control', 'session', 'hub.ts']),
    inspect: new Set(['engine', 'engine:eval', 'orchestration', 'control', 'session', 'hub.ts']),
    orchestration: new Set(['control', 'session', 'hub.ts']),
    control: new Set(['session', 'hub.ts']),
  }

  const violations: string[] = []
  for (const file of files(HUB)) {
    const fromArea = hubArea(file)
    const forbidden = FORBIDDEN_RUNTIME[fromArea]
    if (!forbidden) continue
    for (const imp of extractRelativeImports(readFileSync(file, 'utf8'))) {
      if (imp.typeOnly) continue
      const target = resolve(dirname(file), imp.spec)
      if (!target.startsWith(HUB + '/')) continue
      const toArea = hubArea(target)
      if (forbidden.has(toArea)) {
        violations.push(`${relative(SRC, file)} (${fromArea}) -> ${imp.spec} (${toArea})`)
      }
    }
  }
  assert.deepEqual(violations, [])
})

test('src/ has zero circular runtime imports', () => {
  const adj = new Map<string, string[]>()
  for (const file of files(SRC)) {
    const rel = relative(SRC, file)
    const deps: string[] = []
    for (const imp of extractRelativeImports(readFileSync(file, 'utf8'))) {
      if (imp.typeOnly) continue
      const target = resolve(dirname(file), imp.spec)
      if (!target.startsWith(SRC + '/')) continue
      deps.push(relative(SRC, target))
    }
    adj.set(rel, deps)
  }

  let nextIndex = 0
  const indices = new Map<string, number>()
  const lowlink = new Map<string, number>()
  const onStack = new Set<string>()
  const stack: string[] = []
  const cycles: string[][] = []

  const strongConnect = (v: string) => {
    indices.set(v, nextIndex)
    lowlink.set(v, nextIndex)
    nextIndex++
    stack.push(v)
    onStack.add(v)

    for (const w of adj.get(v) ?? []) {
      if (!adj.has(w)) continue
      if (!indices.has(w)) {
        strongConnect(w)
        lowlink.set(v, Math.min(lowlink.get(v)!, lowlink.get(w)!))
      } else if (onStack.has(w)) {
        lowlink.set(v, Math.min(lowlink.get(v)!, indices.get(w)!))
      }
    }

    if (lowlink.get(v) === indices.get(v)) {
      const comp: string[] = []
      while (true) {
        const w = stack.pop()!
        onStack.delete(w)
        comp.push(w)
        if (w === v) break
      }
      if (comp.length > 1) {
        comp.sort()
        cycles.push(comp)
      }
    }
  }

  for (const v of adj.keys()) {
    if (!indices.has(v)) strongConnect(v)
  }
  assert.deepEqual(cycles, [])
})
