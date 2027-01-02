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
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const REPO_ROOT = resolve(import.meta.dirname, '../..')
const WRAPPER_SOURCE = resolve(REPO_ROOT, 'scripts/run-dart.mjs')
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
  const root = mkdtempSync(join(tmpdir(), 'superagent-run-dart-'))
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

  const scriptPath = join(scriptsDir, 'run-dart.mjs')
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
  exitCode?: number
}

function writeFakeExecutable(filePath: string, opts: FakeBinOptions): void {
  mkdirSync(resolve(filePath, '..'), { recursive: true })
  const script = `#!${process.execPath}
const fs = require('node:fs')
const args = process.argv.slice(2)
const entry = { label: ${JSON.stringify(opts.label)}, cwd: process.cwd(), args }
fs.appendFileSync(${JSON.stringify(opts.logFile)}, JSON.stringify(entry) + '\\n')
process.exit(${JSON.stringify(opts.exitCode ?? 0)})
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

test('resolves Dart executable in order: DART_BIN > FLUTTER_BIN sibling > fvm > .fvmrc cache > dart on PATH', () => {
  const sandbox = createSandbox()
  try {
    const customDartBin = join(sandbox.root, 'custom/dart-bin')
    const fvmBin = join(sandbox.pathDir, 'fvm')
    const cacheBin = join(sandbox.homeDir, 'fvm/versions/3.47.9/bin/dart')
    const flutterDir = join(sandbox.root, 'flutter-sdk/bin')
    const flutterBin = join(flutterDir, 'flutter')
    const siblingDartBin = join(flutterDir, 'dart')
    const pathDartBin = join(sandbox.pathDir, 'dart')

    writeFakeExecutable(customDartBin, { label: 'dart-bin-env', logFile: sandbox.logFile })
    writeFakeExecutable(fvmBin, { label: 'fvm-path', logFile: sandbox.logFile })
    writeFakeExecutable(cacheBin, { label: 'fvm-cache', logFile: sandbox.logFile })
    writeFakeExecutable(flutterBin, { label: 'flutter-bin', logFile: sandbox.logFile })
    writeFakeExecutable(siblingDartBin, { label: 'flutter-sibling', logFile: sandbox.logFile })
    writeFakeExecutable(pathDartBin, { label: 'dart-path', logFile: sandbox.logFile })

    const args = ['format', '--output=none', '--set-exit-if-changed', 'lib', 'test']

    // 1. DART_BIN takes precedence over everything
    const res1 = runWrapper(sandbox, args, { DART_BIN: customDartBin, FLUTTER_BIN: flutterBin })
    assert.equal(res1.status, 0, res1.stderr)

    // 2. sibling dart next to FLUTTER_BIN takes precedence over fvm, cache, and PATH dart
    const res2 = runWrapper(sandbox, args, { FLUTTER_BIN: flutterBin })
    assert.equal(res2.status, 0, res2.stderr)

    // 3. fvm on PATH takes precedence over cache and PATH dart
    const res3 = runWrapper(sandbox, args)
    assert.equal(res3.status, 0, res3.stderr)

    // 4. ~/fvm/versions/3.47.9/bin/dart when fvm is absent
    rmSync(fvmBin)
    const res4 = runWrapper(sandbox, args)
    assert.equal(res4.status, 0, res4.stderr)

    // 5. dart on PATH when cache is absent
    rmSync(cacheBin)
    const res5 = runWrapper(sandbox, args)
    assert.equal(res5.status, 0, res5.stderr)

    const invocations = readInvocations(sandbox.logFile)
    assert.deepEqual(
      invocations.map((i) => ({ label: i.label, args: i.args })),
      [
        { label: 'dart-bin-env', args },
        { label: 'flutter-sibling', args },
        { label: 'fvm-path', args: ['dart', ...args] },
        { label: 'fvm-cache', args },
        { label: 'dart-path', args },
      ],
    )
    const canonicalGuiDir = realpathSync(sandbox.guiDir)
    for (const inv of invocations) {
      assert.equal(realpathSync(inv.cwd), canonicalGuiDir)
    }
  } finally {
    sandbox.cleanup()
  }
})

test('executes directly when invoked through a symlinked directory path', () => {
  const sandbox = createSandbox()
  const linkParent = mkdtempSync(join(tmpdir(), 'superagent-run-dart-link-'))
  try {
    const pathDartBin = join(sandbox.pathDir, 'dart')
    writeFakeExecutable(pathDartBin, { label: 'dart-path', logFile: sandbox.logFile })

    const symlinkRoot = join(linkParent, 'linked-root')
    symlinkSync(sandbox.root, symlinkRoot, 'dir')
    const symlinkScript = join(symlinkRoot, 'scripts/run-dart.mjs')

    const res = spawnSync(process.execPath, [symlinkScript, 'format', 'lib'], {
      cwd: symlinkRoot,
      env: { HOME: sandbox.homeDir, PATH: sandbox.pathDir },
      encoding: 'utf8',
    })
    assert.equal(res.status, 0, res.stderr)
    const invocations = readInvocations(sandbox.logFile)
    assert.equal(invocations.length, 1)
    assert.equal(realpathSync(invocations[0].cwd), realpathSync(sandbox.guiDir))
  } finally {
    rmSync(linkParent, { recursive: true, force: true })
    sandbox.cleanup()
  }
})

test('fails with non-zero exit code and names required .fvmrc version when no Dart SDK exists', () => {
  const sandbox = createSandbox()
  try {
    const res = runWrapper(sandbox, ['format', 'lib', 'test'], { PATH: '' })
    assert.notEqual(res.status, 0)
    assert.match(res.stderr, /3\.47\.9/)
    assert.match(res.stderr, /DART_BIN/)
  } finally {
    sandbox.cleanup()
  }
})

test('propagates non-zero exit code from dart format', () => {
  const sandbox = createSandbox()
  try {
    const pathDartBin = join(sandbox.pathDir, 'dart')
    writeFakeExecutable(pathDartBin, {
      label: 'dart-path',
      logFile: sandbox.logFile,
      exitCode: 1,
    })

    const res = runWrapper(sandbox, ['format', '--output=none', '--set-exit-if-changed', 'lib'])
    assert.equal(res.status, 1)
  } finally {
    sandbox.cleanup()
  }
})
