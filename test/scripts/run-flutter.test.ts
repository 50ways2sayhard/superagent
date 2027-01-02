import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  chmodSync,
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const REPO_ROOT = resolve(import.meta.dirname, '../..')
const WRAPPER_SOURCE = resolve(REPO_ROOT, 'scripts/run-flutter.mjs')
const FVM_SDK_RUNNER_SOURCE = resolve(REPO_ROOT, 'scripts/lib/fvm-sdk-runner.mjs')
const FVMRC_SOURCE = resolve(REPO_ROOT, '.fvmrc')

interface Sandbox {
  root: string
  scriptPath: string
  guiDir: string
  homeDir: string
  pathDir: string
  logFile: string
  cleanup: () => void
}

function createSandbox(): Sandbox {
  const root = mkdtempSync(join(tmpdir(), 'superagent-run-flutter-'))
  const scriptsDir = join(root, 'scripts')
  const scriptsLibDir = join(scriptsDir, 'lib')
  const guiDir = join(root, 'clients/gui')
  const homeDir = join(root, 'home')
  const pathDir = join(root, 'bin')
  const logFile = join(root, 'invocations.jsonl')

  mkdirSync(scriptsLibDir, { recursive: true })
  mkdirSync(guiDir, { recursive: true })
  mkdirSync(homeDir, { recursive: true })
  mkdirSync(pathDir, { recursive: true })

  const scriptPath = join(scriptsDir, 'run-flutter.mjs')
  copyFileSync(WRAPPER_SOURCE, scriptPath)
  copyFileSync(FVM_SDK_RUNNER_SOURCE, join(scriptsLibDir, 'fvm-sdk-runner.mjs'))
  copyFileSync(FVMRC_SOURCE, join(root, '.fvmrc'))

  return {
    root,
    scriptPath,
    guiDir,
    homeDir,
    pathDir,
    logFile,
    cleanup: () => rmSync(root, { recursive: true, force: true }),
  }
}

interface FakeBinOptions {
  label: string
  logFile: string
  exitCodes?: Record<string, number>
  createPackageConfigOnPubGet?: boolean
}

function writeFakeExecutable(filePath: string, opts: FakeBinOptions): void {
  mkdirSync(resolve(filePath, '..'), { recursive: true })
  const script = `#!${process.execPath}
const fs = require('node:fs')
const path = require('node:path')
const args = process.argv.slice(2)
const entry = { label: ${JSON.stringify(opts.label)}, cwd: process.cwd(), args }
fs.appendFileSync(${JSON.stringify(opts.logFile)}, JSON.stringify(entry) + '\\n')
const isPubGet = (args[0] === 'pub' && args[1] === 'get') || (args[0] === 'flutter' && args[1] === 'pub' && args[2] === 'get')
if (${JSON.stringify(Boolean(opts.createPackageConfigOnPubGet))} && isPubGet) {
  const dartTool = path.join(process.cwd(), '.dart_tool')
  fs.mkdirSync(dartTool, { recursive: true })
  fs.writeFileSync(path.join(dartTool, 'package_config.json'), '{}')
}
const exitCodes = ${JSON.stringify(opts.exitCodes ?? {})}
const key = isPubGet ? 'pub-get' : (args[0] === 'flutter' ? args[1] : args[0])
const code = exitCodes[key] ?? 0
process.exit(code)
`
  writeFileSync(filePath, script, 'utf8')
  chmodSync(filePath, 0o755)
}

interface Invocation {
  label: string
  cwd: string
  args: string[]
}

function readInvocations(logFile: string): Invocation[] {
  try {
    return readFileSync(logFile, 'utf8')
      .trim()
      .split('\n')
      .filter(Boolean)
      .map((line) => JSON.parse(line) as Invocation)
  } catch {
    return []
  }
}

function runWrapper(
  sandbox: Sandbox,
  args: string[],
  envOverrides: Record<string, string | undefined> = {},
) {
  const env: Record<string, string> = {
    HOME: sandbox.homeDir,
    PATH: sandbox.pathDir,
  }
  for (const [k, v] of Object.entries(envOverrides)) {
    if (v === undefined) {
      delete env[k]
    } else {
      env[k] = v
    }
  }
  return spawnSync(process.execPath, [sandbox.scriptPath, ...args], {
    cwd: sandbox.root,
    env,
    encoding: 'utf8',
  })
}

function markWarmCheckout(sandbox: Sandbox): void {
  const dartTool = join(sandbox.guiDir, '.dart_tool')
  mkdirSync(dartTool, { recursive: true })
  writeFileSync(join(dartTool, 'package_config.json'), '{}', 'utf8')
}

test('resolves Flutter executable in order: FLUTTER_BIN > fvm > .fvmrc cache > flutter on PATH', () => {
  const sandbox = createSandbox()
  try {
    markWarmCheckout(sandbox)

    const customBin = join(sandbox.root, 'custom/flutter-bin')
    const fvmBin = join(sandbox.pathDir, 'fvm')
    const cacheBin = join(sandbox.homeDir, 'fvm/versions/3.47.9/bin/flutter')
    const pathFlutterBin = join(sandbox.pathDir, 'flutter')

    writeFakeExecutable(customBin, { label: 'flutter-bin-env', logFile: sandbox.logFile })
    writeFakeExecutable(fvmBin, { label: 'fvm-path', logFile: sandbox.logFile })
    writeFakeExecutable(cacheBin, { label: 'fvm-cache', logFile: sandbox.logFile })
    writeFakeExecutable(pathFlutterBin, { label: 'flutter-path', logFile: sandbox.logFile })

    // 1. FLUTTER_BIN takes precedence over fvm, cache, and PATH flutter
    const res1 = runWrapper(sandbox, ['analyze', '--no-pub'], { FLUTTER_BIN: customBin })
    assert.equal(res1.status, 0, res1.stderr)

    // 2. fvm on PATH takes precedence over cache and PATH flutter
    const res2 = runWrapper(sandbox, ['analyze', '--no-pub'])
    assert.equal(res2.status, 0, res2.stderr)

    // 3. ~/fvm/versions/3.47.9/bin/flutter takes precedence over PATH flutter when fvm is absent
    rmSync(fvmBin)
    const res3 = runWrapper(sandbox, ['analyze', '--no-pub'])
    assert.equal(res3.status, 0, res3.stderr)

    // 4. flutter on PATH is used when FLUTTER_BIN, fvm, and cache are absent
    rmSync(cacheBin)
    const res4 = runWrapper(sandbox, ['analyze', '--no-pub'])
    assert.equal(res4.status, 0, res4.stderr)

    const invocations = readInvocations(sandbox.logFile)
    assert.deepEqual(
      invocations.map((i) => ({ label: i.label, args: i.args })),
      [
        { label: 'flutter-bin-env', args: ['analyze', '--no-pub'] },
        { label: 'fvm-path', args: ['flutter', 'analyze', '--no-pub'] },
        { label: 'fvm-cache', args: ['analyze', '--no-pub'] },
        { label: 'flutter-path', args: ['analyze', '--no-pub'] },
      ],
    )
    for (const inv of invocations) {
      assert.equal(inv.cwd, realpathSync(sandbox.guiDir))
    }
  } finally {
    sandbox.cleanup()
  }
})

test('fails with non-zero exit code and names required .fvmrc version when no Flutter SDK exists', () => {
  const sandbox = createSandbox()
  try {
    const res = runWrapper(sandbox, ['analyze', '--no-pub'], { PATH: '' })
    assert.notEqual(res.status, 0)
    assert.match(res.stderr, /3\.47\.9/)
    assert.match(res.stderr, /FLUTTER_BIN/)
  } finally {
    sandbox.cleanup()
  }
})

test('fails with non-zero exit code when FLUTTER_BIN points to a missing executable', () => {
  const sandbox = createSandbox()
  try {
    const pathFlutterBin = join(sandbox.pathDir, 'flutter')
    writeFakeExecutable(pathFlutterBin, { label: 'flutter-path', logFile: sandbox.logFile })

    const res = runWrapper(sandbox, ['analyze', '--no-pub'], {
      FLUTTER_BIN: join(sandbox.root, 'does-not-exist/flutter'),
    })
    assert.notEqual(res.status, 0)
    assert.match(res.stderr, /FLUTTER_BIN/)
    assert.match(res.stderr, /3\.47\.9/)
    assert.deepEqual(readInvocations(sandbox.logFile), [])
  } finally {
    sandbox.cleanup()
  }
})

test('clean checkout runs pub get --enforce-lockfile before analyze --no-pub and test --no-pub, while warm checkout preserves --no-pub without pub get', () => {
  const sandbox = createSandbox()
  try {
    const flutterBin = join(sandbox.pathDir, 'flutter')
    writeFakeExecutable(flutterBin, {
      label: 'flutter-path',
      logFile: sandbox.logFile,
      createPackageConfigOnPubGet: true,
    })

    // Clean checkout: analyze --no-pub bootstraps pub get first
    const cleanAnalyze = runWrapper(sandbox, ['analyze', '--no-pub'])
    assert.equal(cleanAnalyze.status, 0, cleanAnalyze.stderr)

    // Now warm (package_config.json was created by pub get): test --no-pub skips pub get
    const warmTest = runWrapper(sandbox, ['test', '--no-pub'])
    assert.equal(warmTest.status, 0, warmTest.stderr)

    // Remove package_config.json to verify clean checkout also bootstraps for test --no-pub
    rmSync(join(sandbox.guiDir, '.dart_tool'), { recursive: true, force: true })
    const cleanTest = runWrapper(sandbox, ['test', '--no-pub'])
    assert.equal(cleanTest.status, 0, cleanTest.stderr)

    // Warm again: analyze --no-pub skips pub get
    const warmAnalyze = runWrapper(sandbox, ['analyze', '--no-pub'])
    assert.equal(warmAnalyze.status, 0, warmAnalyze.stderr)

    assert.deepEqual(
      readInvocations(sandbox.logFile).map((i) => i.args),
      [
        ['pub', 'get', '--enforce-lockfile'],
        ['analyze', '--no-pub'],
        ['test', '--no-pub'],
        ['pub', 'get', '--enforce-lockfile'],
        ['test', '--no-pub'],
        ['analyze', '--no-pub'],
      ],
    )
  } finally {
    sandbox.cleanup()
  }
})

test('propagates non-zero exit codes strictly from pub get and from analyze/test', () => {
  const sandbox = createSandbox()
  try {
    const flutterBin = join(sandbox.pathDir, 'flutter')

    // Clean checkout where pub get fails: propagate exit code 69 and do not run analyze
    writeFakeExecutable(flutterBin, {
      label: 'flutter-path',
      logFile: sandbox.logFile,
      exitCodes: { 'pub-get': 69 },
    })
    const pubFail = runWrapper(sandbox, ['analyze', '--no-pub'])
    assert.equal(pubFail.status, 69)
    assert.deepEqual(
      readInvocations(sandbox.logFile).map((i) => i.args),
      [['pub', 'get', '--enforce-lockfile']],
    )

    // Warm checkout where test --no-pub fails: propagate exit code 2
    markWarmCheckout(sandbox)
    writeFakeExecutable(flutterBin, {
      label: 'flutter-path',
      logFile: sandbox.logFile,
      exitCodes: { test: 2 },
    })
    const testFail = runWrapper(sandbox, ['test', '--no-pub'])
    assert.equal(testFail.status, 2)
    assert.deepEqual(
      readInvocations(sandbox.logFile).map((i) => i.args),
      [
        ['pub', 'get', '--enforce-lockfile'],
        ['test', '--no-pub'],
      ],
    )
  } finally {
    sandbox.cleanup()
  }
})

test('forwards pub get, build defines, and extra test arguments without redundant pub get', () => {
  const sandbox = createSandbox()
  try {
    const flutterBin = join(sandbox.pathDir, 'flutter')
    writeFakeExecutable(flutterBin, {
      label: 'flutter-path',
      logFile: sandbox.logFile,
    })

    // Explicit pub get runs once unlocked even on a clean checkout
    const pubRes = runWrapper(sandbox, ['pub', 'get'])
    assert.equal(pubRes.status, 0, pubRes.stderr)

    // Explicit pub get --enforce-lockfile forwards the flag unchanged
    const enforcedPubRes = runWrapper(sandbox, ['pub', 'get', '--enforce-lockfile'])
    assert.equal(enforcedPubRes.status, 0, enforcedPubRes.stderr)

    // Build commands forward --dart-define flags unchanged without extra pub get
    const buildRes = runWrapper(sandbox, [
      'build',
      'web',
      '--release',
      '--dart-define=SA_COMMIT=deadbeef',
      '--dart-define=SA_DIRTY=clean',
    ])
    assert.equal(buildRes.status, 0, buildRes.stderr)

    // Warm checkout forwards extra test file arguments while keeping --no-pub
    markWarmCheckout(sandbox)
    const filteredTest = runWrapper(sandbox, ['test', '--no-pub', 'test/contract_test.dart'])
    assert.equal(filteredTest.status, 0, filteredTest.stderr)

    assert.deepEqual(
      readInvocations(sandbox.logFile).map((i) => i.args),
      [
        ['pub', 'get'],
        ['pub', 'get', '--enforce-lockfile'],
        [
          'build',
          'web',
          '--release',
          '--dart-define=SA_COMMIT=deadbeef',
          '--dart-define=SA_DIRTY=clean',
        ],
        ['test', '--no-pub', 'test/contract_test.dart'],
      ],
    )
  } finally {
    sandbox.cleanup()
  }
})
