import { test } from 'node:test'
import assert from 'node:assert/strict'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { expandHome } from '../../src/config/path.ts'
import {
  expandHome as hubExpandHome,
  isPathInside,
  isProtectedMetadataPath,
  isSensitiveFilePath,
} from '../../src/hub/shared/path-guard.ts'
import { isPathInside as guardIsPathInside } from '../../src/hub/control/guard.ts'

test('canonical helper re-exports preserve function identity', () => {
  assert.strictEqual(hubExpandHome, expandHome)
  assert.strictEqual(guardIsPathInside, isPathInside)
})

test('expandHome expands ~, ~/, and ~\\ prefixes', () => {
  const home = '/mock/home'
  assert.equal(expandHome('~', home), home)
  assert.equal(expandHome('~/', home), join(home, ''))
  assert.equal(expandHome('~/projects/app', home), join(home, 'projects/app'))
  assert.equal(expandHome('~\\', home), join(home, ''))
  assert.equal(expandHome('~\\projects\\app', home), join(home, 'projects\\app'))
  assert.equal(expandHome('  ~  ', home), home)
  assert.equal(expandHome('  ~/sub/dir  ', home), join(home, 'sub/dir'))
  assert.equal(expandHome('  ~\\sub\\dir  ', home), join(home, 'sub\\dir'))
})

test('expandHome preserves untrimmed non-tilde inputs and ~otheruser paths', () => {
  const home = '/mock/home'
  assert.equal(expandHome('  /var/tmp/work  ', home), '  /var/tmp/work  ')
  assert.equal(expandHome('  relative/path  ', home), '  relative/path  ')
  assert.equal(expandHome('~otheruser/docs', home), '~otheruser/docs')
  assert.equal(expandHome('', home), '')
  assert.equal(expandHome('~'), homedir())
})

test('isPathInside allows equal and child paths', () => {
  assert.equal(isPathInside('/tmp/workspace', '/tmp/workspace'), true)
  assert.equal(isPathInside('/tmp/workspace/file.ts', '/tmp/workspace'), true)
  assert.equal(isPathInside('/tmp/workspace/a/b/c.ts', '/tmp/workspace'), true)
  assert.equal(isPathInside('/', '/'), true)
  assert.equal(isPathInside('/tmp/workspace/file.ts', '/'), true)
})

test('isPathInside rejects parent escapes, sibling prefix traps, and outside paths', () => {
  assert.equal(isPathInside('/tmp', '/tmp/workspace'), false)
  assert.equal(isPathInside('/tmp/workspace/..', '/tmp/workspace'), false)
  assert.equal(isPathInside('/tmp/workspace/../other', '/tmp/workspace'), false)
  assert.equal(isPathInside('/tmp/workspace-other/file.ts', '/tmp/workspace'), false)
  assert.equal(isPathInside('/etc/passwd', '/tmp/workspace'), false)
})

test('isSensitiveFilePath allows ordinary source files and ignores parent segments outside baseDir', () => {
  const baseDir = '/Users/alice/secrets-service/credential-app'
  assert.equal(isSensitiveFilePath(baseDir, baseDir), false)
  assert.equal(isSensitiveFilePath(join(baseDir, 'src/index.ts'), baseDir), false)
  assert.equal(isSensitiveFilePath(join(baseDir, 'src/auth/secret_manager.ts'), baseDir), false)
  assert.equal(isSensitiveFilePath(join(baseDir, 'lib/credential_store.dart'), baseDir), false)
  assert.equal(isSensitiveFilePath(join(baseDir, 'docs/secrets.md'), baseDir), false)
  assert.equal(isSensitiveFilePath('/repo/src/auth/secret_manager.ts'), false)
  assert.equal(isSensitiveFilePath('/repo/lib/credential_store.dart'), false)
})

test('isSensitiveFilePath blocks real credential files, keys, dbs, and sensitive directories', () => {
  const baseDir = '/Users/alice/secrets-service/credential-app'
  for (const rel of [
    '.env',
    '.env.local',
    'auth.json',
    'integrations.yaml',
    'mcps.yaml',
    'plugins.yaml',
    'server.key',
    'cert.pem',
    'id_ed25519',
    'id_rsa.pub',
    'hub.db',
    'superagent.db-wal',
    'secrets',
    'secrets/token.txt',
    'secrets/helper.ts',
    'secrets.go/',
    'credentials.ts/',
    'credentials.ts/prod.txt',
    'my.secrets.md/notes.txt',
    'credentials/gcp.json',
    'my_secret_tokens.txt',
    'secret_config.json',
    'credentials.yaml',
    'secrets.sql',
    'credentials_dump.sql',
    'secret_blob',
  ]) {
    assert.equal(
      isSensitiveFilePath(join(baseDir, rel), baseDir),
      true,
      `expected ${rel} inside baseDir to be blocked`,
    )
  }
  assert.equal(isSensitiveFilePath('/tmp/my_secret_tokens.txt'), true)
  assert.equal(isSensitiveFilePath('/Users/alice/.ssh/id_ed25519'), true)
})

test('isProtectedMetadataPath blocks .git and .superagent paths while ignoring parent segments outside baseDir', () => {
  const baseDir = '/Users/alice/.superagent/work/worktrees/my-app'
  assert.equal(isProtectedMetadataPath(baseDir, baseDir), false)
  assert.equal(isProtectedMetadataPath(join(baseDir, 'src/index.ts'), baseDir), false)
  assert.equal(isProtectedMetadataPath(join(baseDir, '.gitignore'), baseDir), false)
  assert.equal(isProtectedMetadataPath(join(baseDir, '.github/workflows/ci.yml'), baseDir), false)
  assert.equal(isProtectedMetadataPath(join(baseDir, '.githooks/pre-commit'), baseDir), false)

  for (const rel of [
    '.git',
    '.git/config',
    '.git/hooks/pre-commit',
    '.GIT/config',
    'packages/sub/.git/config',
    '.superagent',
    '.superagent/launch.json',
    '.superagent/plans/spec.md',
    '.SUPERAGENT/launch.json',
  ]) {
    assert.equal(
      isProtectedMetadataPath(join(baseDir, rel), baseDir),
      true,
      `expected ${rel} inside baseDir to be blocked`,
    )
  }

  assert.equal(isProtectedMetadataPath('/tmp/repo/.git/config'), true)
  assert.equal(isProtectedMetadataPath('/Users/alice/.superagent/hub.yaml'), true)
  assert.equal(isProtectedMetadataPath('/tmp/repo/src/index.ts'), false)
})
