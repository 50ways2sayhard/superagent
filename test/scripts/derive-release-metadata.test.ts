import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'

interface ReleaseMetadata {
  tag: string
  buildName: string
  buildNumber: string
  commitSha: string
  isPrerelease: boolean
  shouldPublish: boolean
}

interface DeriveReleaseMetadataModule {
  deriveReleaseMetadata: (env?: Record<string, string | undefined>) => ReleaseMetadata
  formatGithubOutputs: (metadata: ReleaseMetadata) => string
}

const REPO_ROOT = resolve(import.meta.dirname, '../..')
const SCRIPT_PATH = resolve(REPO_ROOT, 'scripts/derive-release-metadata.mjs')
const SCRIPT_URL = pathToFileURL(SCRIPT_PATH).href
const VALID_SHA = '0123456789abcdef0123456789abcdef01234567'
const APPLE_BUNDLE_VERSION_RE = /^(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*)){0,2}$/

const { deriveReleaseMetadata } = (await import(SCRIPT_URL)) as DeriveReleaseMetadataModule

function compareBundleVersions(a: string, b: string): number {
  assert.match(a, APPLE_BUNDLE_VERSION_RE, `Invalid CFBundleVersion: ${a}`)
  assert.match(b, APPLE_BUNDLE_VERSION_RE, `Invalid CFBundleVersion: ${b}`)
  const partsA = a.split('.').map(Number)
  const partsB = b.split('.').map(Number)
  const len = Math.max(partsA.length, partsB.length)
  for (let i = 0; i < len; i += 1) {
    const numA = partsA[i] ?? 0
    const numB = partsB[i] ?? 0
    if (numA !== numB) {
      return numA - numB
    }
  }
  return 0
}

function makeTagEnv(tag: string, runNumber: string): Record<string, string> {
  return {
    EVENT_NAME: 'push',
    REF_TYPE: 'tag',
    RAW_REF_NAME: tag,
    INPUT_TAG: '',
    COMMIT_SHA: VALID_SHA,
    RUN_NUMBER: runNumber,
  }
}

test('derives strictly monotonic Apple-compliant CFBundleVersion across prerelease and stable tags', () => {
  const sequence = [
    {
      tag: 'v0.6.0-rc.1',
      run: '101',
      expectedBuildName: '0.6.0',
      expectedBuildNumber: '6000.0.101',
      prerelease: true,
    },
    {
      tag: 'v0.6.0-rc.2',
      run: '102',
      expectedBuildName: '0.6.0',
      expectedBuildNumber: '6000.0.102',
      prerelease: true,
    },
    {
      tag: 'v0.6.0',
      run: '103',
      expectedBuildName: '0.6.0',
      expectedBuildNumber: '6000.1.0',
      prerelease: false,
    },
    {
      tag: 'v0.6.1-rc.1',
      run: '104',
      expectedBuildName: '0.6.1',
      expectedBuildNumber: '6001.0.104',
      prerelease: true,
    },
    {
      tag: 'v0.6.1',
      run: '105',
      expectedBuildName: '0.6.1',
      expectedBuildNumber: '6001.1.0',
      prerelease: false,
    },
  ]

  const derived = sequence.map((item) => {
    const meta = deriveReleaseMetadata(makeTagEnv(item.tag, item.run))
    assert.equal(meta.tag, item.tag)
    assert.equal(meta.buildName, item.expectedBuildName)
    assert.equal(meta.buildNumber, item.expectedBuildNumber)
    assert.equal(meta.commitSha, VALID_SHA)
    assert.equal(meta.isPrerelease, item.prerelease)
    assert.equal(meta.shouldPublish, true)
    assert.match(meta.buildNumber, APPLE_BUNDLE_VERSION_RE)
    return meta.buildNumber
  })

  // Legacy integer build numbers from prior releases sort strictly below new dotted prereleases.
  assert.ok(compareBundleVersions('5000', derived[0]!) < 0)

  for (let i = 1; i < derived.length; i += 1) {
    assert.ok(
      compareBundleVersions(derived[i - 1]!, derived[i]!) < 0,
      `Expected ${derived[i - 1]} < ${derived[i]}`,
    )
  }

  // Large RUN_NUMBER on a prerelease must never collide with or exceed the stable build.
  const largeRunPrerelease = deriveReleaseMetadata(makeTagEnv('v0.6.0-rc.99', '999999'))
  assert.equal(largeRunPrerelease.buildNumber, '6000.0.999999')
  assert.ok(compareBundleVersions(largeRunPrerelease.buildNumber, '6000.1.0') < 0)
})

test('preserves v0.0.0-dryrun.* build number derivation and workflow_dispatch defaults', () => {
  const dryrun42 = deriveReleaseMetadata({
    EVENT_NAME: 'workflow_dispatch',
    REF_TYPE: 'branch',
    RAW_REF_NAME: 'master',
    INPUT_TAG: '',
    COMMIT_SHA: VALID_SHA,
    RUN_NUMBER: '42',
  })
  assert.deepEqual(dryrun42, {
    tag: 'v0.0.0-dryrun.42',
    buildName: '0.0.0',
    buildNumber: '42',
    commitSha: VALID_SHA,
    isPrerelease: true,
    shouldPublish: false,
  })

  const dryrun0 = deriveReleaseMetadata({
    EVENT_NAME: 'workflow_dispatch',
    REF_TYPE: 'branch',
    RAW_REF_NAME: 'master',
    INPUT_TAG: '',
    COMMIT_SHA: VALID_SHA,
    RUN_NUMBER: '0',
  })
  assert.deepEqual(dryrun0, {
    tag: 'v0.0.0-dryrun.0',
    buildName: '0.0.0',
    buildNumber: '1',
    commitSha: VALID_SHA,
    isPrerelease: true,
    shouldPublish: false,
  })

  const dispatchWithTag = deriveReleaseMetadata({
    EVENT_NAME: 'workflow_dispatch',
    REF_TYPE: 'branch',
    RAW_REF_NAME: 'master',
    INPUT_TAG: 'v0.6.0',
    COMMIT_SHA: VALID_SHA,
    RUN_NUMBER: '55',
  })
  assert.deepEqual(dispatchWithTag, {
    tag: 'v0.6.0',
    buildName: '0.6.0',
    buildNumber: '6000.1.0',
    commitSha: VALID_SHA,
    isPrerelease: false,
    shouldPublish: false,
  })

  // Non-zero prerelease with RUN_NUMBER=0 clamps effective run number to 1.
  const zeroRunPrerelease = deriveReleaseMetadata(makeTagEnv('v0.6.0-rc.1', '0'))
  assert.equal(zeroRunPrerelease.buildNumber, '6000.0.1')
})

test('accepts maximum 32-bit-safe SemVer bounds and rejects out-of-bounds components', () => {
  const maxValid = deriveReleaseMetadata(makeTagEnv('v2146.999.999', '7'))
  assert.equal(maxValid.buildName, '2146.999.999')
  assert.equal(maxValid.buildNumber, '2146999999.1.0')

  assert.throws(
    () => deriveReleaseMetadata(makeTagEnv('v2147.0.0', '1')),
    /MAJOR version out of bounds/,
  )
  assert.throws(
    () => deriveReleaseMetadata(makeTagEnv('v0.1000.0', '1')),
    /MINOR version out of bounds/,
  )
  assert.throws(
    () => deriveReleaseMetadata(makeTagEnv('v0.0.1000', '1')),
    /PATCH version out of bounds/,
  )
})

test('rejects invalid tags, commit SHAs, run numbers, and unsupported events', () => {
  for (const badTag of ['0.6.0', 'v0.6', 'v01.0.0', 'v0.6.0+build.1', 'v0.6.0-rc..1', '']) {
    assert.throws(
      () => deriveReleaseMetadata(makeTagEnv(badTag, '1')),
      /Tag must match strict semver/,
      `Expected tag ${JSON.stringify(badTag)} to fail`,
    )
  }

  assert.throws(
    () =>
      deriveReleaseMetadata({
        ...makeTagEnv('v0.6.0', '1'),
        COMMIT_SHA: 'not-a-sha',
      }),
    /Invalid commit SHA/,
  )

  assert.throws(
    () =>
      deriveReleaseMetadata({
        ...makeTagEnv('v0.6.0', '1'),
        COMMIT_SHA: VALID_SHA.toUpperCase(),
      }),
    /Invalid commit SHA/,
  )

  assert.throws(
    () =>
      deriveReleaseMetadata({
        ...makeTagEnv('v0.6.0', 'abc'),
      }),
    /Invalid run number/,
  )

  assert.throws(
    () =>
      deriveReleaseMetadata({
        EVENT_NAME: 'pull_request',
        REF_TYPE: 'branch',
        RAW_REF_NAME: 'master',
        INPUT_TAG: '',
        COMMIT_SHA: VALID_SHA,
        RUN_NUMBER: '1',
      }),
    /Unsupported event/,
  )

  assert.throws(
    () =>
      deriveReleaseMetadata({
        EVENT_NAME: 'push',
        REF_TYPE: 'branch',
        RAW_REF_NAME: 'v0.6.0',
        INPUT_TAG: '',
        COMMIT_SHA: VALID_SHA,
        RUN_NUMBER: '1',
      }),
    /Unsupported event/,
  )
})

test('CLI execution writes all expected keys to GITHUB_OUTPUT and fails cleanly on invalid input', () => {
  const dir = mkdtempSync(join(tmpdir(), 'superagent-release-meta-'))
  try {
    const outputFile = join(dir, 'github_output.txt')
    writeFileSync(outputFile, '')

    const okRes = spawnSync(process.execPath, [SCRIPT_PATH], {
      env: {
        ...process.env,
        ...makeTagEnv('v0.6.0-rc.2', '102'),
        GITHUB_OUTPUT: outputFile,
      },
      encoding: 'utf8',
    })
    assert.equal(okRes.status, 0, okRes.stderr)
    assert.match(
      okRes.stdout,
      /Validated release metadata: tag=v0\.6\.0-rc\.2 build=0\.6\.0\+6000\.0\.102/,
    )

    const written = readFileSync(outputFile, 'utf8')
    assert.equal(
      written,
      [
        'tag=v0.6.0-rc.2',
        'build_name=0.6.0',
        'build_number=6000.0.102',
        `commit_sha=${VALID_SHA}`,
        'is_prerelease=true',
        'should_publish=true',
      ].join('\n') + '\n',
    )

    const failRes = spawnSync(process.execPath, [SCRIPT_PATH], {
      env: {
        ...process.env,
        ...makeTagEnv('v0.6.0+invalid', '102'),
        GITHUB_OUTPUT: outputFile,
      },
      encoding: 'utf8',
    })
    assert.equal(failRes.status, 1)
    assert.match(failRes.stderr, /^::error::Tag must match strict semver/)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
