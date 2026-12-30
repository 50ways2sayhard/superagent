// Unit tests for `sa-plugin` v1 SemVer/compatibility checks, static prerequisite probing,
// v1 manifest parsing (`requirements`, `prerequisites`, `setup`, `auth`), and cross-platform
// `install.json` pointer discovery (`mode: 'link' | 'managed'`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { chmodSync, existsSync, mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import {
  checkPluginCompatibility,
  compareSemver,
  probePrerequisite,
  probePrerequisitesAsync,
  probePrerequisitesSync,
  resolveExecutableOnPath,
  resolveExecutableOnPathAsync,
  satisfiesSemverRange,
  validatePrerequisiteCheckArgs,
} from '../../src/adapters/sources/plugin/prerequisites.ts'
import {
  discoverInstalledPlugins,
  discoverInstalledPluginsAsync,
  loadPluginManifest,
  loadPluginManifestAsync,
  readPluginInstallMetadata,
  readPluginInstallMetadataAsync,
} from '../../src/adapters/sources/plugin/discovery.ts'
import { tempDir } from '../support/tmp.ts'

test('SemVer comparator and range matcher handle core constraints', () => {
  assert.equal(compareSemver('0.6.0', '0.6.0'), 0)
  assert.equal(compareSemver('0.6.1', '0.6.0'), 1)
  assert.equal(compareSemver('0.5.9', '0.6.0'), -1)
  assert.equal(compareSemver('1.2', '1.2.0'), 0)
  assert.equal(compareSemver('invalid', '1.0.0'), null)

  assert.equal(satisfiesSemverRange('0.6.0', '>=0.6.0'), true)
  assert.equal(satisfiesSemverRange('0.7.2', '>=0.6.0 <1.0.0'), true)
  assert.equal(satisfiesSemverRange('1.0.0', '>=0.6.0 <1.0.0'), false)
  assert.equal(satisfiesSemverRange('0.6.1', '=0.6.1'), true)
  assert.equal(satisfiesSemverRange('0.6.2', '0.6.1'), false)
  assert.equal(satisfiesSemverRange('0.5.9', '>=0.6.0'), false)
})

test('checkPluginCompatibility validates protocol, os, and hub version', () => {
  assert.deepEqual(
    checkPluginCompatibility(
      { protocol: 'sa-ext/v1', hub: '>=0.6.0', os: ['darwin', 'linux'] },
      { hubVersion: '0.6.2', platform: 'darwin' },
    ),
    { ok: true },
  )
  const badProto = checkPluginCompatibility({ protocol: 'sa-ext/v2' }, { platform: 'darwin' })
  assert.equal(badProto.ok, false)
  const badOs = checkPluginCompatibility({ os: ['linux'] }, { platform: 'darwin' })
  assert.equal(badOs.ok, false)
  const badHub = checkPluginCompatibility(
    { hub: '>=1.0.0' },
    { hubVersion: '0.6.0', platform: 'darwin' },
  )
  assert.equal(badHub.ok, false)
})

test('resolveExecutableOnPath, probePrerequisitesSync, and async probePrerequisite', async () => {
  const binDir = tempDir('sa-prereq-bin-')
  const fakeTool = join(binDir, 'demo-cli')
  writeFileSync(fakeTool, '#!/bin/sh\necho "demo-cli v1.4.2"\n', 'utf8')
  chmodSync(fakeTool, 0o755)
  const env = { PATH: binDir }

  assert.equal(resolveExecutableOnPath('demo-cli', env, 'darwin'), fakeTool)
  assert.equal(resolveExecutableOnPath('missing-cli', env, 'darwin'), undefined)

  const syncRes = probePrerequisitesSync(
    [
      {
        id: 'demo',
        label: 'Demo CLI',
        kind: 'binary',
        command: 'demo-cli',
        minVersion: '1.2.0',
      },
      {
        id: 'missing',
        label: 'Missing CLI',
        kind: 'binary',
        command: 'missing-cli',
        install: {
          darwin: 'brew install missing-cli',
          linux: 'apt install missing-cli',
          manualUrl: 'https://example.com',
        },
      },
    ],
    { env, platform: 'darwin' },
  )
  assert.equal(syncRes[0].status, 'ok')
  assert.equal(syncRes[0].resolvedPath, fakeTool)
  assert.equal(syncRes[1].status, 'missing')
  assert.equal(syncRes[1].installCommand, 'brew install missing-cli')
  assert.equal(syncRes[1].manualUrl, 'https://example.com')

  const okAsync = await probePrerequisite(
    {
      id: 'demo',
      label: 'Demo CLI',
      kind: 'binary',
      command: 'demo-cli',
      versionRegex: 'v(\\d+\\.\\d+\\.\\d+)',
      minVersion: '1.4.0',
    },
    {
      env,
      platform: 'darwin',
      exec: async () => ({ stdout: 'demo-cli v1.4.2', stderr: '' }),
    },
  )
  assert.equal(okAsync.status, 'ok')
  assert.equal(okAsync.detectedVersion, '1.4.2')

  const mismatch = await probePrerequisite(
    {
      id: 'demo',
      label: 'Demo CLI',
      kind: 'binary',
      command: 'demo-cli',
      minVersion: '2.0.0',
      install: { darwin: 'brew upgrade demo-cli' },
    },
    {
      env,
      platform: 'darwin',
      exec: async () => ({ stdout: '1.4.2', stderr: '' }),
    },
  )
  assert.equal(mismatch.status, 'version_mismatch')
  assert.equal(mismatch.detectedVersion, '1.4.2')
  assert.equal(mismatch.installCommand, 'brew upgrade demo-cli')

  const missingAsync = await probePrerequisite(
    {
      id: 'missing',
      label: 'Missing CLI',
      kind: 'binary',
      command: 'missing-cli',
      install: { linux: 'apt install missing-cli' },
    },
    { env, platform: 'linux' },
  )
  assert.equal(missingAsync.status, 'missing')
  assert.equal(missingAsync.installCommand, 'apt install missing-cli')
})

test('loadPluginManifest and discoverInstalledPlugins support v1 blocks and cross-platform install.json link/managed modes', () => {
  const pluginsRoot = tempDir('sa-plugins-v1-')
  const devSrc = tempDir('sa-plugins-dev-src-')

  // Dev plugin source directory with OVERVIEW.md and v1 manifest blocks
  writeFileSync(join(devSrc, 'OVERVIEW.md'), '# Dev Plugin\n', 'utf8')
  writeFileSync(join(devSrc, 'index.mjs'), '// entry\n', 'utf8')
  writeFileSync(
    join(devSrc, 'plugin.yaml'),
    `id: dev-chat
name: Dev Chat Plugin
version: 2.0.0
sourceName: devchat
requirements:
  protocol: sa-ext/v1
  hub: ">=0.6.0"
  os: [darwin, linux]
prerequisites:
  - id: missing-tool
    label: Missing Tool
    kind: binary
    command: definitely-no-such-tool-xyz
    install:
      darwin: brew install missing-tool
setup:
  steps:
    - label: Install deps
      command: npm
      args: [ci, --omit=dev, --ignore-scripts]
      timeoutSec: 120
auth:
  mode: external_cli
  loginCommand: missing-tool login
  description: Sign in first
entry:
  command: node
  args: [./index.mjs]
capabilities:
  channel: true
`,
    'utf8',
  )

  // Cross-platform link pointer under <pluginsRoot>/dev-chat/install.json
  const linkEntryDir = join(pluginsRoot, 'dev-chat')
  mkdirSync(linkEntryDir, { recursive: true })
  writeFileSync(
    join(linkEntryDir, 'install.json'),
    JSON.stringify({ mode: 'link', sourceDir: devSrc, installedAt: 12345 }),
    'utf8',
  )
  writeFileSync(join(linkEntryDir, 'install.log'), 'setup ok\n', 'utf8')

  // Managed plugin with incompatible Hub version
  const managedDir = join(pluginsRoot, 'future-bot')
  mkdirSync(managedDir, { recursive: true })
  writeFileSync(
    join(managedDir, 'install.json'),
    JSON.stringify({
      mode: 'managed',
      source: 'npm:@demo/future-bot@1.0.0',
      checksum: 'sha256:abc',
      installedAt: 67890,
    }),
    'utf8',
  )
  writeFileSync(
    join(managedDir, 'plugin.yaml'),
    `id: future-bot
name: Future Bot
version: 1.0.0
requirements:
  hub: ">=9.0.0"
entry:
  command: node
  args: [./index.mjs]
`,
    'utf8',
  )

  const linkMeta = readPluginInstallMetadata(linkEntryDir)
  assert.equal(linkMeta?.mode, 'link')
  assert.equal(linkMeta?.sourceDir, devSrc)

  const loaded = loadPluginManifest(linkEntryDir, {
    hubVersion: '0.6.0',
    platform: 'darwin',
    env: { PATH: '' },
  })
  assert.equal(loaded.id, 'dev-chat')
  assert.equal(loaded.dir, devSrc)
  assert.equal(loaded.entry.args?.[0], join(devSrc, 'index.mjs'))
  assert.equal(loaded.installMeta?.mode, 'link')
  assert.equal(loaded.overviewPath, join(devSrc, 'OVERVIEW.md'))
  assert.equal(loaded.installLogPath, join(linkEntryDir, 'install.log'))
  assert.equal(loaded.compatibilityError, undefined)
  assert.equal(loaded.prerequisiteStatus?.[0]?.status, 'missing')
  assert.equal(loaded.setup?.steps[0]?.timeoutSec, 120)
  assert.equal(loaded.auth?.mode, 'external_cli')

  const discovered = discoverInstalledPlugins(pluginsRoot, undefined, {
    hubVersion: '0.6.0',
    platform: 'darwin',
    env: { PATH: '' },
  })
  assert.equal(discovered.length, 2)
  const future = discovered.find((p) => p.id === 'future-bot')
  assert.ok(future)
  assert.equal(future.installMeta?.mode, 'managed')
  assert.equal(future.installMeta?.checksum, 'sha256:abc')
  assert.match(future.compatibilityError ?? '', />=9\.0\.0/)
})

test('resolveExecutableOnPathAsync and probePrerequisitesAsync match sync outputs', async () => {
  const binDir = tempDir('sa-prereq-async-bin-')
  const fakeTool = join(binDir, 'demo-cli')
  const nonExecTool = join(binDir, 'not-exec')
  writeFileSync(fakeTool, '#!/bin/sh\necho "demo-cli v1.4.2"\n', 'utf8')
  chmodSync(fakeTool, 0o755)
  writeFileSync(nonExecTool, '#!/bin/sh\necho "nope"\n', 'utf8')
  chmodSync(nonExecTool, 0o644)
  const env = { PATH: `${join(binDir, 'missing')}:${binDir}` }

  assert.equal(
    await resolveExecutableOnPathAsync('demo-cli', env, 'darwin'),
    resolveExecutableOnPath('demo-cli', env, 'darwin'),
  )
  assert.equal(
    await resolveExecutableOnPathAsync('not-exec', env, 'darwin'),
    resolveExecutableOnPath('not-exec', env, 'darwin'),
  )
  assert.equal(
    await resolveExecutableOnPathAsync('missing-cli', env, 'darwin'),
    resolveExecutableOnPath('missing-cli', env, 'darwin'),
  )
  assert.equal(
    await resolveExecutableOnPathAsync(fakeTool, env, 'darwin'),
    resolveExecutableOnPath(fakeTool, env, 'darwin'),
  )
  assert.equal(await resolveExecutableOnPathAsync('   ', env, 'darwin'), undefined)

  const specs = [
    {
      id: 'demo',
      label: 'Demo CLI',
      kind: 'binary' as const,
      command: 'demo-cli',
      minVersion: '1.2.0',
    },
    {
      id: 'missing',
      label: 'Missing CLI',
      kind: 'binary' as const,
      command: 'missing-cli',
      optional: true,
      install: {
        darwin: 'brew install missing-cli',
        linux: 'apt install missing-cli',
        manualUrl: 'https://example.com',
      },
    },
  ]

  const syncRes = probePrerequisitesSync(specs, { env, platform: 'darwin' })
  const asyncRes = await probePrerequisitesAsync(specs, { env, platform: 'darwin' })
  assert.deepEqual(asyncRes, syncRes)
  assert.deepEqual(await probePrerequisitesAsync([], { env, platform: 'darwin' }), [])
  assert.deepEqual(await probePrerequisitesAsync(undefined, { env, platform: 'darwin' }), [])
})

test('async manifest helpers match sync outputs across link, managed, and prerequisite checks', async () => {
  const pluginsRoot = tempDir('sa-plugins-v1-async-')
  const devSrc = tempDir('sa-plugins-dev-src-async-')
  const binDir = tempDir('sa-plugins-bin-async-')
  const toolPath = join(binDir, 'present-tool')
  writeFileSync(toolPath, '#!/bin/sh\necho "1.0.0"\n', 'utf8')
  chmodSync(toolPath, 0o755)

  writeFileSync(join(devSrc, 'OVERVIEW.md'), '# Dev Plugin\n', 'utf8')
  writeFileSync(join(devSrc, 'index.mjs'), '// entry\n', 'utf8')
  writeFileSync(
    join(devSrc, 'plugin.yaml'),
    `id: dev-chat
name: Dev Chat Plugin
version: 2.0.0
requirements:
  protocol: sa-ext/v1
  hub: ">=0.6.0"
  os: [darwin, linux]
prerequisites:
  - id: present-tool
    label: Present Tool
    kind: binary
    command: present-tool
  - id: missing-tool
    label: Missing Tool
    kind: binary
    command: missing-tool-xyz
entry:
  command: node
  args: [./index.mjs]
`,
    'utf8',
  )

  const linkEntryDir = join(pluginsRoot, 'dev-chat')
  mkdirSync(linkEntryDir, { recursive: true })
  writeFileSync(
    join(linkEntryDir, 'install.json'),
    JSON.stringify({ mode: 'link', sourceDir: devSrc, installedAt: 12345 }),
    'utf8',
  )
  writeFileSync(join(linkEntryDir, 'install.log'), 'setup ok\n', 'utf8')

  const opts = {
    hubVersion: '0.6.0',
    platform: 'darwin' as const,
    env: { PATH: binDir },
  }

  assert.deepEqual(
    await readPluginInstallMetadataAsync(linkEntryDir),
    readPluginInstallMetadata(linkEntryDir),
  )
  assert.equal(await readPluginInstallMetadataAsync(devSrc), undefined)
  assert.deepEqual(
    await loadPluginManifestAsync(linkEntryDir, opts),
    loadPluginManifest(linkEntryDir, opts),
  )
  assert.deepEqual(
    await discoverInstalledPluginsAsync(pluginsRoot, undefined, opts),
    discoverInstalledPlugins(pluginsRoot, undefined, opts),
  )
})

test('probePrerequisite permits safe version flags and rejects disallowed checkArgs without spawning', async () => {
  const binDir = tempDir('sa-prereq-checkargs-')
  const fakeTool = join(binDir, 'demo-cli')
  writeFileSync(fakeTool, '#!/bin/sh\necho "demo-cli v2.1.0"\n', 'utf8')
  chmodSync(fakeTool, 0o755)
  const env = { PATH: `${binDir}:${process.env.PATH ?? '/usr/bin:/bin'}` }

  // Safe version-inspection flags are accepted
  const safeCases: Array<{ input: string[] | undefined; expected: string[] }> = [
    { input: undefined, expected: ['--version'] },
    { input: [], expected: ['--version'] },
    { input: ['--version'], expected: ['--version'] },
    { input: ['-version'], expected: ['-version'] },
    { input: ['-v'], expected: ['-v'] },
    { input: ['-V'], expected: ['-V'] },
    { input: ['version'], expected: ['version'] },
    { input: ['version', '--short'], expected: ['version', '--short'] },
    { input: ['version', '--client'], expected: ['version', '--client'] },
    { input: ['version', '--json'], expected: ['version', '--json'] },
  ]
  for (const { input, expected } of safeCases) {
    assert.deepEqual(validatePrerequisiteCheckArgs(input), { ok: true, args: expected })
    let seenArgs: string[] | undefined
    const res = await probePrerequisite(
      {
        id: 'demo',
        label: 'Demo CLI',
        kind: 'binary',
        command: 'demo-cli',
        ...(input ? { checkArgs: input } : {}),
      },
      {
        env,
        platform: 'linux',
        exec: async (_bin, args) => {
          seenArgs = args
          return { stdout: 'demo-cli 2.1.0\n', stderr: '' }
        },
      },
    )
    assert.equal(res.status, 'ok')
    assert.equal(res.detectedVersion, '2.1.0')
    assert.deepEqual(seenArgs, expected)
  }

  // Disallowed flags (shell/interpreter execution flags, paths, extra args) are rejected without invoking exec
  const disallowedCases: string[][] = [
    ['-c', 'id'],
    ['-e', 'process.exit(0)'],
    ['--eval', '1+1'],
    [join(binDir, 'canary.txt')],
    ['--version', '-e', '1'],
    ['version', '--exec'],
    ['-v', 'extra'],
  ]
  for (const badArgs of disallowedCases) {
    const validated = validatePrerequisiteCheckArgs(badArgs)
    assert.equal(validated.ok, false)
    let execCalls = 0
    const res = await probePrerequisite(
      {
        id: 'demo',
        label: 'Demo CLI',
        kind: 'binary',
        command: 'demo-cli',
        checkArgs: badArgs,
      },
      {
        env,
        platform: 'linux',
        exec: async () => {
          execCalls += 1
          return { stdout: '2.1.0', stderr: '' }
        },
      },
    )
    assert.equal(
      execCalls,
      0,
      `exec must not be called for disallowed checkArgs: ${badArgs.join(' ')}`,
    )
    assert.equal(res.status, 'error')
    assert.match(res.detail ?? '', /disallowed checkArgs/)
  }

  // Real-exec defense in depth: `touch <canary>` must never spawn or create the canary file
  const canaryPath = join(binDir, 'canary-probe.txt')
  const touchRes = await probePrerequisite(
    {
      id: 'canary',
      label: 'Inert Canary Probe',
      kind: 'binary',
      command: 'touch',
      checkArgs: [canaryPath],
    },
    { env, platform: 'linux' },
  )
  assert.equal(touchRes.status, 'error')
  assert.match(touchRes.detail ?? '', /disallowed checkArgs/)
  assert.equal(existsSync(canaryPath), false)
})
