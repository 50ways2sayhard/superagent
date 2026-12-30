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

interface DependabotGroup {
  patterns?: unknown
  'update-types'?: unknown
}

interface DependabotUpdate {
  'package-ecosystem'?: unknown
  directory?: unknown
  schedule?: { interval?: unknown } | null
  'open-pull-requests-limit'?: unknown
  groups?: Record<string, DependabotGroup> | null
}

interface DependabotConfig {
  version?: unknown
  updates?: DependabotUpdate[]
}

const DEPENDENCY_SECTIONS = ['dependencies', 'devDependencies', 'optionalDependencies'] as const
const PUBSPEC_DEPENDENCY_SECTIONS = ['dependencies', 'dev_dependencies'] as const

function validateDependabotConfig(dependabotContent: string): void {
  const config = parseYaml(dependabotContent) as DependabotConfig | null

  assert.ok(config && typeof config === 'object', '.github/dependabot.yml must be a YAML object')
  assert.equal(config.version, 2, '.github/dependabot.yml must specify version: 2')
  assert.ok(Array.isArray(config.updates), '.github/dependabot.yml must define an updates list')

  const requiredEntries = [
    {
      ecosystem: 'github-actions',
      directory: '/',
      requireBoundedPrLimit: false,
      requireMinorPatchGrouping: false,
    },
    {
      ecosystem: 'npm',
      directory: '/',
      requireBoundedPrLimit: true,
      requireMinorPatchGrouping: true,
    },
    {
      ecosystem: 'pub',
      directory: '/clients/gui',
      requireBoundedPrLimit: true,
      requireMinorPatchGrouping: true,
    },
  ] as const

  const updates: DependabotUpdate[] = config.updates

  for (const required of requiredEntries) {
    const entry: DependabotUpdate | undefined = updates.find(
      (item) =>
        item?.['package-ecosystem'] === required.ecosystem &&
        item?.directory === required.directory,
    )
    assert.ok(
      entry,
      `.github/dependabot.yml must configure package-ecosystem "${required.ecosystem}" at directory "${required.directory}"`,
    )
    assert.equal(
      entry.schedule?.interval,
      'weekly',
      `.github/dependabot.yml "${required.ecosystem}" entry must use a weekly schedule`,
    )

    if (required.requireBoundedPrLimit) {
      const limit = entry['open-pull-requests-limit']
      assert.ok(
        typeof limit === 'number' && Number.isSafeInteger(limit) && limit >= 1 && limit <= 10,
        `.github/dependabot.yml "${required.ecosystem}" entry must set a bounded open-pull-requests-limit (1-10)`,
      )
    }

    const groups: DependabotGroup[] =
      entry.groups && typeof entry.groups === 'object' ? Object.values(entry.groups) : []
    assert.ok(
      groups.length > 0,
      `.github/dependabot.yml "${required.ecosystem}" entry must define at least one dependency group`,
    )

    const hasWildcardGroup = groups.some((group) => {
      const patterns = Array.isArray(group?.patterns) ? group.patterns : []
      if (!patterns.includes('*')) return false
      if (!required.requireMinorPatchGrouping) return true
      const updateTypes = Array.isArray(group?.['update-types']) ? group['update-types'] : []
      return (
        updateTypes.includes('minor') &&
        updateTypes.includes('patch') &&
        !updateTypes.includes('major')
      )
    })

    assert.ok(
      hasWildcardGroup,
      required.requireMinorPatchGrouping
        ? `.github/dependabot.yml "${required.ecosystem}" entry must group wildcard minor/patch updates while keeping major upgrades separate`
        : `.github/dependabot.yml "${required.ecosystem}" entry must group wildcard updates`,
    )
  }
}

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

test('.github/dependabot.yml covers github-actions, npm, and pub with weekly grouping and bounded PR limits', () => {
  const dependabotContent = readFileSync(resolve(ROOT, '.github/dependabot.yml'), 'utf8')
  validateDependabotConfig(dependabotContent)
})

test('validateDependabotConfig fails when an ecosystem entry is missing or unbounded', () => {
  const missingPubConfig = `
version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "weekly"
    groups:
      github-actions:
        patterns:
          - "*"
  - package-ecosystem: "npm"
    directory: "/"
    schedule:
      interval: "weekly"
    open-pull-requests-limit: 5
    groups:
      npm-minor-and-patch:
        patterns:
          - "*"
        update-types:
          - "minor"
          - "patch"
`
  assert.throws(
    () => validateDependabotConfig(missingPubConfig),
    /package-ecosystem "pub" at directory "\/clients\/gui"/,
  )

  const unboundedNpmConfig = `
version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "weekly"
    groups:
      github-actions:
        patterns:
          - "*"
  - package-ecosystem: "npm"
    directory: "/"
    schedule:
      interval: "weekly"
    groups:
      npm-minor-and-patch:
        patterns:
          - "*"
        update-types:
          - "minor"
          - "patch"
  - package-ecosystem: "pub"
    directory: "/clients/gui"
    schedule:
      interval: "weekly"
    open-pull-requests-limit: 5
    groups:
      pub-minor-and-patch:
        patterns:
          - "*"
        update-types:
          - "minor"
          - "patch"
`
  assert.throws(
    () => validateDependabotConfig(unboundedNpmConfig),
    /"npm" entry must set a bounded open-pull-requests-limit/,
  )
})
