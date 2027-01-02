import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import {
  accessSync,
  chmodSync,
  constants,
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { parse as parseYaml } from 'yaml'

const REPO_ROOT = resolve(import.meta.dirname, '../..')
const HOOK_SOURCE = resolve(REPO_ROOT, '.githooks/pre-commit')
const RUN_DART_SOURCE = resolve(REPO_ROOT, 'scripts/run-dart.mjs')
const FVM_SDK_RUNNER_SOURCE = resolve(REPO_ROOT, 'scripts/lib/fvm-sdk-runner.mjs')
const OXFMTRC_SOURCE = resolve(REPO_ROOT, '.oxfmtrc.json')
const OXLINTRC_SOURCE = resolve(REPO_ROOT, '.oxlintrc.json')
const FVMRC_SOURCE = resolve(REPO_ROOT, '.fvmrc')
const NODE_MODULES_SOURCE = resolve(REPO_ROOT, 'node_modules')

interface GitSandbox {
  root: string
  cleanup: () => void
}

function runGit(cwd: string, args: string[], envOverrides: Record<string, string> = {}) {
  return spawnSync('git', args, {
    cwd,
    env: {
      ...process.env,
      GIT_AUTHOR_NAME: 'Test User',
      GIT_AUTHOR_EMAIL: 'test@example.com',
      GIT_COMMITTER_NAME: 'Test User',
      GIT_COMMITTER_EMAIL: 'test@example.com',
      ...envOverrides,
    },
    encoding: 'utf8',
  })
}

function createGitSandbox(): GitSandbox {
  const root = mkdtempSync(join(tmpdir(), 'superagent-pre-commit-'))
  mkdirSync(join(root, '.githooks'), { recursive: true })
  mkdirSync(join(root, 'scripts/lib'), { recursive: true })
  mkdirSync(join(root, 'src'), { recursive: true })
  mkdirSync(join(root, 'clients/gui/lib'), { recursive: true })

  copyFileSync(HOOK_SOURCE, join(root, '.githooks/pre-commit'))
  chmodSync(join(root, '.githooks/pre-commit'), 0o755)
  copyFileSync(RUN_DART_SOURCE, join(root, 'scripts/run-dart.mjs'))
  copyFileSync(FVM_SDK_RUNNER_SOURCE, join(root, 'scripts/lib/fvm-sdk-runner.mjs'))
  copyFileSync(OXFMTRC_SOURCE, join(root, '.oxfmtrc.json'))
  copyFileSync(OXLINTRC_SOURCE, join(root, '.oxlintrc.json'))
  copyFileSync(FVMRC_SOURCE, join(root, '.fvmrc'))
  symlinkSync(NODE_MODULES_SOURCE, join(root, 'node_modules'), 'dir')

  const init = runGit(root, ['init'])
  assert.equal(init.status, 0, init.stderr)
  const hookCfg = runGit(root, ['config', 'core.hooksPath', '.githooks'])
  assert.equal(hookCfg.status, 0, hookCfg.stderr)

  return {
    root,
    cleanup: () => rmSync(root, { recursive: true, force: true }),
  }
}

test('.githooks/pre-commit exists and is executable', () => {
  accessSync(HOOK_SOURCE, constants.X_OK)
})

test('blocks commit for unformatted staged .ts file and prints npm run format:ts', () => {
  const sandbox = createGitSandbox()
  try {
    writeFileSync(join(sandbox.root, 'src/bad.ts'), 'export const x   =   "unformatted";\n', 'utf8')
    assert.equal(runGit(sandbox.root, ['add', 'src/bad.ts']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'test bad ts'])
    assert.notEqual(commit.status, 0)
    assert.match(commit.stderr, /npm run format:ts/)
  } finally {
    sandbox.cleanup()
  }
})

test('blocks commit for staged .ts file with oxlint violation', () => {
  const sandbox = createGitSandbox()
  try {
    // Properly formatted by oxfmt, but violates no-var in .oxlintrc.json
    writeFileSync(join(sandbox.root, 'src/lint-bad.ts'), 'export var x = 1\n', 'utf8')
    assert.equal(runGit(sandbox.root, ['add', 'src/lint-bad.ts']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'test lint bad'])
    assert.notEqual(commit.status, 0)
    assert.match(commit.stderr, /npm run lint/)
  } finally {
    sandbox.cleanup()
  }
})

test('blocks commit for staged .ts file with oxlint warning', () => {
  const sandbox = createGitSandbox()
  try {
    // Properly formatted by oxfmt, but triggers eslint(no-useless-escape) warning
    writeFileSync(join(sandbox.root, 'src/lint-warn.ts'), 'export const re = /[\\[]/\n', 'utf8')
    assert.equal(runGit(sandbox.root, ['add', 'src/lint-warn.ts']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'test lint warning'])
    assert.notEqual(commit.status, 0)
    assert.match(commit.stderr, /npm run lint/)
  } finally {
    sandbox.cleanup()
  }
})

test('blocks commit when one side of a src/domain/ import cycle is staged against a committed peer', () => {
  const sandbox = createGitSandbox()
  try {
    mkdirSync(join(sandbox.root, 'src/domain'), { recursive: true })
    writeFileSync(
      join(sandbox.root, 'src/domain/a.ts'),
      "import { b } from './b.ts'\n\nexport const a = b + 1\n",
      'utf8',
    )
    writeFileSync(join(sandbox.root, 'src/domain/b.ts'), 'export const b = 1\n', 'utf8')
    assert.equal(runGit(sandbox.root, ['add', 'src/domain/a.ts', 'src/domain/b.ts']).status, 0)
    const initCommit = runGit(sandbox.root, ['commit', '-m', 'init domain modules'])
    assert.equal(initCommit.status, 0, `${initCommit.stdout}\n${initCommit.stderr}`)

    writeFileSync(
      join(sandbox.root, 'src/domain/b.ts'),
      "import { a } from './a.ts'\n\nexport const b = a + 1\n",
      'utf8',
    )
    assert.equal(runGit(sandbox.root, ['add', 'src/domain/b.ts']).status, 0)

    const cycleCommit = runGit(sandbox.root, ['commit', '-m', 'introduce cycle in b'])
    assert.notEqual(cycleCommit.status, 0)
    assert.match(cycleCommit.stderr, /npm run lint/)
    assert.match(`${cycleCommit.stdout}\n${cycleCommit.stderr}`, /no-cycle/)
  } finally {
    sandbox.cleanup()
  }
})

test('allows commit when an import cycle exists only in an unstaged working-tree edit of another file', () => {
  const sandbox = createGitSandbox()
  try {
    mkdirSync(join(sandbox.root, 'src/domain'), { recursive: true })
    const aPath = join(sandbox.root, 'src/domain/a.ts')
    const bPath = join(sandbox.root, 'src/domain/b.ts')
    writeFileSync(aPath, 'export const a = 1\n', 'utf8')
    writeFileSync(bPath, 'export const b = 2\n', 'utf8')
    assert.equal(runGit(sandbox.root, ['add', 'src/domain/a.ts', 'src/domain/b.ts']).status, 0)
    const initCommit = runGit(sandbox.root, ['commit', '-m', 'init acyclic domain modules'])
    assert.equal(initCommit.status, 0, `${initCommit.stdout}\n${initCommit.stderr}`)

    const unstagedA = "import { b } from './b.ts'\n\nexport const a = b + 1\n"
    writeFileSync(aPath, unstagedA, 'utf8')

    writeFileSync(bPath, "import { a } from './a.ts'\n\nexport const b = a + 1\n", 'utf8')
    assert.equal(runGit(sandbox.root, ['add', 'src/domain/b.ts']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'stage b importing committed a'])
    assert.equal(commit.status, 0, `${commit.stdout}\n${commit.stderr}`)
    assert.equal(readFileSync(aPath, 'utf8'), unstagedA)
  } finally {
    sandbox.cleanup()
  }
})

test('handles staged file rename and deletion cleanly while materializing module trees for oxlint', () => {
  const sandbox = createGitSandbox()
  try {
    mkdirSync(join(sandbox.root, 'src/domain'), { recursive: true })
    writeFileSync(join(sandbox.root, 'src/domain/old-peer.ts'), 'export const peer = 1\n', 'utf8')
    writeFileSync(
      join(sandbox.root, 'src/domain/obsolete.ts'),
      'export const obsolete = 2\n',
      'utf8',
    )
    writeFileSync(
      join(sandbox.root, 'src/domain/consumer.ts'),
      "import { peer } from './old-peer.ts'\n\nexport const value = peer + 1\n",
      'utf8',
    )
    assert.equal(
      runGit(sandbox.root, [
        'add',
        'src/domain/old-peer.ts',
        'src/domain/obsolete.ts',
        'src/domain/consumer.ts',
      ]).status,
      0,
    )
    const initCommit = runGit(sandbox.root, ['commit', '-m', 'init modules for rename and delete'])
    assert.equal(initCommit.status, 0, `${initCommit.stdout}\n${initCommit.stderr}`)

    assert.equal(
      runGit(sandbox.root, ['mv', 'src/domain/old-peer.ts', 'src/domain/new-peer.ts']).status,
      0,
    )
    assert.equal(runGit(sandbox.root, ['rm', 'src/domain/obsolete.ts']).status, 0)
    writeFileSync(
      join(sandbox.root, 'src/domain/consumer.ts'),
      "import { peer } from './new-peer.ts'\n\nexport const value = peer + 1\n",
      'utf8',
    )
    assert.equal(runGit(sandbox.root, ['add', 'src/domain/consumer.ts']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'rename peer and delete obsolete'])
    assert.equal(commit.status, 0, `${commit.stdout}\n${commit.stderr}`)
  } finally {
    sandbox.cleanup()
  }
})

test('blocks commit for unformatted staged .dart file and prints npm run gui:format', () => {
  const sandbox = createGitSandbox()
  try {
    const fakeDart = join(sandbox.root, 'fake-dart')
    writeFileSync(
      fakeDart,
      `#!${process.execPath}
process.exit(1)
`,
      'utf8',
    )
    chmodSync(fakeDart, 0o755)

    writeFileSync(
      join(sandbox.root, 'clients/gui/lib/bad.dart'),
      'void main(){print("hi");}\n',
      'utf8',
    )
    assert.equal(runGit(sandbox.root, ['add', 'clients/gui/lib/bad.dart']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'test bad dart'], {
      DART_BIN: fakeDart,
    })
    assert.notEqual(commit.status, 0)
    assert.match(commit.stderr, /npm run gui:format/)
  } finally {
    sandbox.cleanup()
  }
})

test('allows commit for clean staged .ts and .dart files without modifying unstaged working tree files', () => {
  const sandbox = createGitSandbox()
  try {
    const fakeDart = join(sandbox.root, 'fake-dart')
    writeFileSync(
      fakeDart,
      `#!${process.execPath}
process.exit(0)
`,
      'utf8',
    )
    chmodSync(fakeDart, 0o755)

    const unstagedPath = join(sandbox.root, 'src/unstaged-dirty.ts')
    const unstagedContent = 'export const dirty   =   "do not touch";\n'
    writeFileSync(unstagedPath, unstagedContent, 'utf8')

    writeFileSync(join(sandbox.root, 'src/clean.ts'), 'export const clean = 1\n', 'utf8')
    writeFileSync(
      join(sandbox.root, 'clients/gui/lib/clean.dart'),
      "void main() {\n  print('hi');\n}\n",
      'utf8',
    )
    assert.equal(
      runGit(sandbox.root, ['add', 'src/clean.ts', 'clients/gui/lib/clean.dart']).status,
      0,
    )

    const commit = runGit(sandbox.root, ['commit', '-m', 'test clean commit'], {
      DART_BIN: fakeDart,
    })
    assert.equal(commit.status, 0, `${commit.stdout}\n${commit.stderr}`)
    assert.equal(readFileSync(unstagedPath, 'utf8'), unstagedContent)
  } finally {
    sandbox.cleanup()
  }
})

test('validates staged index content on partially staged .ts files (no false pass or false failure)', () => {
  const sandbox = createGitSandbox()
  try {
    const tsFile = join(sandbox.root, 'src/partial.ts')

    // Case 1 (no false pass): staged content is unformatted, working tree has unstaged fix
    writeFileSync(tsFile, 'export const x   =   "unformatted";\n', 'utf8')
    assert.equal(runGit(sandbox.root, ['add', 'src/partial.ts']).status, 0)
    const cleanWorkingTree = "export const x = 'formatted'\n"
    writeFileSync(tsFile, cleanWorkingTree, 'utf8')

    const badCommit = runGit(sandbox.root, ['commit', '-m', 'should fail on staged bad'])
    assert.notEqual(badCommit.status, 0)
    assert.match(badCommit.stderr, /npm run format:ts/)
    assert.equal(readFileSync(tsFile, 'utf8'), cleanWorkingTree)

    // Case 2 (no false failure): staged content is clean, working tree has unstaged unformatted WIP
    assert.equal(runGit(sandbox.root, ['add', 'src/partial.ts']).status, 0)
    const dirtyWorkingTree = 'export const x   =   "unstaged wip";\n'
    writeFileSync(tsFile, dirtyWorkingTree, 'utf8')

    const goodCommit = runGit(sandbox.root, ['commit', '-m', 'should pass on staged clean'])
    assert.equal(goodCommit.status, 0, `${goodCommit.stdout}\n${goodCommit.stderr}`)
    assert.equal(readFileSync(tsFile, 'utf8'), dirtyWorkingTree)
  } finally {
    sandbox.cleanup()
  }
})

test('validates staged index content on partially staged .dart files', () => {
  const sandbox = createGitSandbox()
  try {
    // Fake dart binary that checks whether each passed file contains "BAD_FORMAT"
    const fakeDart = join(sandbox.root, 'fake-dart')
    writeFileSync(
      fakeDart,
      `#!${process.execPath}
const fs = require('node:fs')
const sepIdx = process.argv.indexOf('--')
const files = sepIdx >= 0 ? process.argv.slice(sepIdx + 1) : process.argv.slice(2).filter((a) => !a.startsWith('-'))
for (const f of files) {
  const content = fs.readFileSync(f, 'utf8')
  if (content.includes('BAD_FORMAT')) {
    process.stderr.write('Unformatted: ' + f + '\\n')
    process.exit(1)
  }
}
process.exit(0)
`,
      'utf8',
    )
    chmodSync(fakeDart, 0o755)

    const dartFile = join(sandbox.root, 'clients/gui/lib/partial.dart')

    // Case 1 (no false pass): staged bad, working tree fixed
    writeFileSync(dartFile, '// BAD_FORMAT\nvoid main() {}\n', 'utf8')
    assert.equal(runGit(sandbox.root, ['add', 'clients/gui/lib/partial.dart']).status, 0)
    const cleanDart = 'void main() {}\n'
    writeFileSync(dartFile, cleanDart, 'utf8')

    const badCommit = runGit(sandbox.root, ['commit', '-m', 'fail staged bad dart'], {
      DART_BIN: fakeDart,
    })
    assert.notEqual(badCommit.status, 0)
    assert.match(badCommit.stderr, /npm run gui:format/)
    assert.equal(readFileSync(dartFile, 'utf8'), cleanDart)

    // Case 2 (no false failure): staged clean, working tree has unstaged BAD_FORMAT
    assert.equal(runGit(sandbox.root, ['add', 'clients/gui/lib/partial.dart']).status, 0)
    const dirtyDart = '// BAD_FORMAT\nvoid main() {}\n'
    writeFileSync(dartFile, dirtyDart, 'utf8')

    const goodCommit = runGit(sandbox.root, ['commit', '-m', 'pass staged clean dart'], {
      DART_BIN: fakeDart,
    })
    assert.equal(goodCommit.status, 0, `${goodCommit.stdout}\n${goodCommit.stderr}`)
    assert.equal(readFileSync(dartFile, 'utf8'), dirtyDart)
  } finally {
    sandbox.cleanup()
  }
})

test('ignores golden contract JSON fixtures in test/contracts/golden/', () => {
  const sandbox = createGitSandbox()
  try {
    mkdirSync(join(sandbox.root, 'test/contracts/golden'), { recursive: true })
    const goldenPath = join(sandbox.root, 'test/contracts/golden/sample.json')
    writeFileSync(
      goldenPath,
      JSON.stringify({ items: ['a', 'b'], nested: { ok: true } }, null, 2) + '\n',
      'utf8',
    )
    assert.equal(runGit(sandbox.root, ['add', 'test/contracts/golden/sample.json']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'update golden fixture'])
    assert.equal(commit.status, 0, `${commit.stdout}\n${commit.stderr}`)
  } finally {
    sandbox.cleanup()
  }
})

test('seeds .fvmrc into staged temp dir so fvm sees pinned version in cwd', () => {
  const sandbox = createGitSandbox()
  try {
    // Commit initial .fvmrc so it lives in the git index
    assert.equal(runGit(sandbox.root, ['add', '.fvmrc']).status, 0)
    assert.equal(runGit(sandbox.root, ['commit', '-m', 'init fvmrc']).status, 0)

    const fakeBinDir = join(sandbox.root, 'fake-bin')
    mkdirSync(fakeBinDir, { recursive: true })
    const fvmReportPath = join(sandbox.root, 'fvm-report.json')
    const fakeFvm = join(fakeBinDir, 'fvm')
    writeFileSync(
      fakeFvm,
      `#!${process.execPath}
const fs = require('node:fs')
const path = require('node:path')
const fvmrcPath = path.join(process.cwd(), '.fvmrc')
const hasFvmrc = fs.existsSync(fvmrcPath)
const flutter = hasFvmrc ? JSON.parse(fs.readFileSync(fvmrcPath, 'utf8')).flutter : null
fs.writeFileSync(
  ${JSON.stringify(fvmReportPath)},
  JSON.stringify({ cwd: process.cwd(), hasFvmrc, flutter, args: process.argv.slice(2) }),
  'utf8',
)
process.exit(hasFvmrc ? 0 : 1)
`,
      'utf8',
    )
    chmodSync(fakeFvm, 0o755)

    // Unstaged working-tree edit to .fvmrc must NOT override the indexed .fvmrc
    writeFileSync(join(sandbox.root, '.fvmrc'), '{"flutter": "0.0.0-unstaged"}\n', 'utf8')

    writeFileSync(
      join(sandbox.root, 'clients/gui/lib/pinned.dart'),
      "void main() {\n  print('hi');\n}\n",
      'utf8',
    )
    assert.equal(runGit(sandbox.root, ['add', 'clients/gui/lib/pinned.dart']).status, 0)

    const envForFvm = {
      DART_BIN: '',
      FLUTTER_BIN: '',
      PATH: `${fakeBinDir}:${process.env.PATH ?? ''}`,
    }

    const commit1 = runGit(
      sandbox.root,
      ['commit', '-m', 'dart commit with indexed fvmrc'],
      envForFvm,
    )
    assert.equal(commit1.status, 0, `${commit1.stdout}\n${commit1.stderr}`)

    const report1 = JSON.parse(readFileSync(fvmReportPath, 'utf8'))
    assert.equal(report1.hasFvmrc, true)
    assert.equal(report1.flutter, '3.47.9')
    assert.equal(report1.args[0], 'dart')
    assert.equal(report1.args[1], 'format')

    // Staged edit to .fvmrc SHOULD be reflected in fvm's cwd
    writeFileSync(join(sandbox.root, '.fvmrc'), '{"flutter": "3.47.9-staged"}\n', 'utf8')
    writeFileSync(
      join(sandbox.root, 'clients/gui/lib/pinned.dart'),
      "void main() {\n  print('updated');\n}\n",
      'utf8',
    )
    assert.equal(runGit(sandbox.root, ['add', '.fvmrc', 'clients/gui/lib/pinned.dart']).status, 0)

    const commit2 = runGit(
      sandbox.root,
      ['commit', '-m', 'dart commit with staged fvmrc'],
      envForFvm,
    )
    assert.equal(commit2.status, 0, `${commit2.stdout}\n${commit2.stderr}`)

    const report2 = JSON.parse(readFileSync(fvmReportPath, 'utf8'))
    assert.equal(report2.hasFvmrc, true)
    assert.equal(report2.flutter, '3.47.9-staged')
  } finally {
    sandbox.cleanup()
  }
})

test('blocks commit for unformatted staged .mjs file in scripts/ and prints npm run format:ts', () => {
  const sandbox = createGitSandbox()
  try {
    writeFileSync(
      join(sandbox.root, 'scripts/bad.mjs'),
      'export const x   =   "unformatted";\n',
      'utf8',
    )
    assert.equal(runGit(sandbox.root, ['add', 'scripts/bad.mjs']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'test bad scripts mjs'])
    assert.notEqual(commit.status, 0)
    assert.match(commit.stderr, /npm run format:ts/)
  } finally {
    sandbox.cleanup()
  }
})

test('blocks commit for staged .mjs file in scripts/ with oxlint violation', () => {
  const sandbox = createGitSandbox()
  try {
    // Properly formatted by oxfmt, but violates no-var in .oxlintrc.json
    writeFileSync(join(sandbox.root, 'scripts/lint-bad.mjs'), 'export var x = 1\n', 'utf8')
    assert.equal(runGit(sandbox.root, ['add', 'scripts/lint-bad.mjs']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'test lint bad scripts mjs'])
    assert.notEqual(commit.status, 0)
    assert.match(commit.stderr, /npm run lint/)
  } finally {
    sandbox.cleanup()
  }
})

test('blocks commit for unformatted staged .mjs file in plugins/ and prints npm run format:ts', () => {
  const sandbox = createGitSandbox()
  try {
    mkdirSync(join(sandbox.root, 'plugins/example'), { recursive: true })
    writeFileSync(
      join(sandbox.root, 'plugins/example/bad.mjs'),
      'export const x   =   "unformatted";\n',
      'utf8',
    )
    assert.equal(runGit(sandbox.root, ['add', 'plugins/example/bad.mjs']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'test bad plugins mjs'])
    assert.notEqual(commit.status, 0)
    assert.match(commit.stderr, /npm run format:ts/)
  } finally {
    sandbox.cleanup()
  }
})

test('blocks commit for staged .mjs file in plugins/ with oxlint violation', () => {
  const sandbox = createGitSandbox()
  try {
    mkdirSync(join(sandbox.root, 'plugins/example'), { recursive: true })
    // Properly formatted by oxfmt, but violates no-var in .oxlintrc.json
    writeFileSync(join(sandbox.root, 'plugins/example/lint-bad.mjs'), 'export var x = 1\n', 'utf8')
    assert.equal(runGit(sandbox.root, ['add', 'plugins/example/lint-bad.mjs']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'test lint bad plugins mjs'])
    assert.notEqual(commit.status, 0)
    assert.match(commit.stderr, /npm run lint/)
  } finally {
    sandbox.cleanup()
  }
})

test('allows clean staged .mjs files in scripts/ and plugins/ and ignores non-JS plugin files', () => {
  const sandbox = createGitSandbox()
  try {
    mkdirSync(join(sandbox.root, 'plugins/examples/python-notice-plugin'), { recursive: true })
    writeFileSync(join(sandbox.root, 'scripts/clean.mjs'), 'export const cleanScript = 1\n', 'utf8')
    writeFileSync(
      join(sandbox.root, 'plugins/examples/python-notice-plugin/clean.mjs'),
      'export const cleanPlugin = 1\n',
      'utf8',
    )
    writeFileSync(
      join(sandbox.root, 'plugins/examples/python-notice-plugin/plugin.py'),
      'def   main( ):\n    print( "hello" )\n',
      'utf8',
    )
    writeFileSync(
      join(sandbox.root, 'plugins/examples/python-notice-plugin/plugin.yaml'),
      'name:   python-notice-plugin\nversion: "0.1.0"\n',
      'utf8',
    )
    assert.equal(
      runGit(sandbox.root, [
        'add',
        'scripts/clean.mjs',
        'plugins/examples/python-notice-plugin/clean.mjs',
        'plugins/examples/python-notice-plugin/plugin.py',
        'plugins/examples/python-notice-plugin/plugin.yaml',
      ]).status,
      0,
    )

    const commit = runGit(sandbox.root, ['commit', '-m', 'test clean scripts and plugins'])
    assert.equal(commit.status, 0, `${commit.stdout}\n${commit.stderr}`)
  } finally {
    sandbox.cleanup()
  }
})

test('blocks commit for unformatted staged .dart file under clients/gui/tool/ and prints npm run gui:format', () => {
  const sandbox = createGitSandbox()
  try {
    const fakeDart = join(sandbox.root, 'fake-dart')
    writeFileSync(
      fakeDart,
      `#!${process.execPath}
process.exit(1)
`,
      'utf8',
    )
    chmodSync(fakeDart, 0o755)

    mkdirSync(join(sandbox.root, 'clients/gui/tool'), { recursive: true })
    writeFileSync(
      join(sandbox.root, 'clients/gui/tool/bad_tool.dart'),
      'void main(){print("hi");}\n',
      'utf8',
    )
    assert.equal(runGit(sandbox.root, ['add', 'clients/gui/tool/bad_tool.dart']).status, 0)

    const commit = runGit(sandbox.root, ['commit', '-m', 'test bad gui tool dart'], {
      DART_BIN: fakeDart,
    })
    assert.notEqual(commit.status, 0)
    assert.match(commit.stderr, /npm run gui:format/)
  } finally {
    sandbox.cleanup()
  }
})

test('package.json gui:format scripts and CI gui-static format step cover lib, test, and tool', () => {
  const extractDartFormatDirs = (cmd: string): string[] => {
    const tokens = cmd.trim().split(/\s+/)
    const formatIdx = tokens.indexOf('format')
    assert.notEqual(formatIdx, -1, `Expected "format" subcommand in: ${cmd}`)
    return tokens.slice(formatIdx + 1).filter((token) => !token.startsWith('-'))
  }

  const pkg = JSON.parse(readFileSync(resolve(REPO_ROOT, 'package.json'), 'utf8')) as {
    scripts?: Record<string, string>
  }
  const guiFormat = pkg.scripts?.['gui:format']
  const guiFormatCheck = pkg.scripts?.['gui:format:check']
  assert.equal(typeof guiFormat, 'string', 'package.json must define scripts["gui:format"]')
  assert.equal(
    typeof guiFormatCheck,
    'string',
    'package.json must define scripts["gui:format:check"]',
  )

  const ci = parseYaml(readFileSync(resolve(REPO_ROOT, '.github/workflows/ci.yml'), 'utf8')) as {
    jobs?: Record<
      string,
      {
        steps?: Array<{ name?: string; run?: string }>
      }
    >
  }
  const guiStaticSteps = ci.jobs?.['gui-static']?.steps ?? []
  const formatStep = guiStaticSteps.find(
    (step) => typeof step.run === 'string' && step.run.includes('dart format'),
  )
  assert.ok(formatStep?.run, '.github/workflows/ci.yml gui-static must define a dart format step')

  const expectedDirs = ['lib', 'test', 'tool']
  assert.deepEqual(extractDartFormatDirs(guiFormat!), expectedDirs)
  assert.deepEqual(extractDartFormatDirs(guiFormatCheck!), expectedDirs)
  assert.deepEqual(extractDartFormatDirs(formatStep.run), expectedDirs)

  for (const dir of expectedDirs) {
    assert.ok(
      existsSync(resolve(REPO_ROOT, 'clients/gui', dir)),
      `Expected clients/gui/${dir} to exist so dart format succeeds`,
    )
  }
})
