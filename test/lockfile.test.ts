import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { parse as parseYaml } from 'yaml'

const ROOT = resolve(import.meta.dirname, '..')
const PUB_DEV_URL = 'https://pub.dev'
const PUB_REFRESH_HINT = 'PUB_HOSTED_URL=https://pub.dev npm run gui:pub-get'

interface DependencySections {
  dependencies?: Record<string, string>
  devDependencies?: Record<string, string>
  optionalDependencies?: Record<string, string>
}

interface PackageLock {
  lockfileVersion?: number
  packages?: Record<string, DependencySections>
}

interface Pubspec {
  dependencies?: Record<string, unknown>
  dev_dependencies?: Record<string, unknown>
}

interface PubspecLockEntry {
  source?: string
  description?: { url?: unknown } | string | null
}

interface PubspecLock {
  packages?: Record<string, PubspecLockEntry>
}

const DEPENDENCY_SECTIONS = ['dependencies', 'devDependencies', 'optionalDependencies'] as const
const PUBSPEC_DEPENDENCY_SECTIONS = ['dependencies', 'dev_dependencies'] as const

function validateFlutterLockfile(pubspecContent: string, lockfileContent: string): void {
  const pubspec = parseYaml(pubspecContent) as Pubspec | null
  const lockfile = parseYaml(lockfileContent) as PubspecLock | null

  assert.ok(
    lockfile &&
      typeof lockfile === 'object' &&
      lockfile.packages &&
      typeof lockfile.packages === 'object',
    `clients/gui/pubspec.lock must define a packages map; regenerate with \`${PUB_REFRESH_HINT}\``,
  )

  const lockedPackages = lockfile.packages

  for (const section of PUBSPEC_DEPENDENCY_SECTIONS) {
    const declared = pubspec?.[section]
    if (!declared || typeof declared !== 'object') continue
    const missing = Object.keys(declared).filter((name) => !Object.hasOwn(lockedPackages, name))
    assert.deepEqual(
      missing,
      [],
      `clients/gui/pubspec.lock is missing ${section} declared in clients/gui/pubspec.yaml: ${missing.join(', ')}; run \`${PUB_REFRESH_HINT}\``,
    )
  }

  const invalidHosts: string[] = []
  for (const [pkgName, entry] of Object.entries(lockedPackages)) {
    if (entry?.source !== 'hosted') continue
    const url =
      entry.description && typeof entry.description === 'object' ? entry.description.url : undefined
    if (url !== PUB_DEV_URL) {
      invalidHosts.push(`${pkgName} (${typeof url === 'string' ? url : String(url)})`)
    }
  }

  assert.deepEqual(
    invalidHosts,
    [],
    `clients/gui/pubspec.lock has hosted packages not pinned to ${PUB_DEV_URL}: ${invalidHosts.slice(0, 5).join(', ')}${invalidHosts.length > 5 ? ` (+${invalidHosts.length - 5} more)` : ''}; regenerate with \`${PUB_REFRESH_HINT}\``,
  )
}

test('package-lock.json root entry stays in sync with package.json', () => {
  const pkg = JSON.parse(readFileSync(resolve(ROOT, 'package.json'), 'utf8')) as DependencySections
  const lock = JSON.parse(readFileSync(resolve(ROOT, 'package-lock.json'), 'utf8')) as PackageLock

  assert.equal(lock.lockfileVersion, 3, 'package-lock.json must use lockfileVersion 3')

  const rootEntry = lock.packages?.['']
  assert.ok(rootEntry, 'package-lock.json must define a root packages[""] entry')

  for (const section of DEPENDENCY_SECTIONS) {
    assert.deepEqual(
      rootEntry[section] ?? {},
      pkg[section] ?? {},
      `package-lock.json packages[""].${section} is out of sync with package.json; run \`npm install --package-lock-only\``,
    )
  }
})

test('clients/gui/pubspec.lock covers pubspec.yaml dependencies and pins hosted packages to https://pub.dev', () => {
  const pubspecContent = readFileSync(resolve(ROOT, 'clients/gui/pubspec.yaml'), 'utf8')
  const lockfileContent = readFileSync(resolve(ROOT, 'clients/gui/pubspec.lock'), 'utf8')

  validateFlutterLockfile(pubspecContent, lockfileContent)
})

test('validateFlutterLockfile fails with an actionable error when a hosted entry uses a non-pub.dev URL', () => {
  const pubspecContent = `
name: superagent_gui
dependencies:
  http: ^1.6.0
`
  const lockfileContent = `
packages:
  http:
    dependency: "direct main"
    description:
      name: http
      sha256: abc123
      url: "https://pub-mirror.example.com"
    source: hosted
    version: "1.6.0"
`

  assert.throws(
    () => validateFlutterLockfile(pubspecContent, lockfileContent),
    /https:\/\/pub\.dev.*https:\/\/pub-mirror\.example\.com.*PUB_HOSTED_URL=https:\/\/pub\.dev npm run gui:pub-get/,
  )
})

test('validateFlutterLockfile fails with an actionable error when a direct dependency is missing from pubspec.lock', () => {
  const pubspecContent = `
name: superagent_gui
dependencies:
  http: ^1.6.0
dev_dependencies:
  bloc_test: ^10.0.0
`
  const lockfileContent = `
packages:
  http:
    dependency: "direct main"
    description:
      name: http
      sha256: abc123
      url: "https://pub.dev"
    source: hosted
    version: "1.6.0"
`

  assert.throws(
    () => validateFlutterLockfile(pubspecContent, lockfileContent),
    /missing dev_dependencies.*bloc_test.*PUB_HOSTED_URL=https:\/\/pub\.dev npm run gui:pub-get/,
  )
})
