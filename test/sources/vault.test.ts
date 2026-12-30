// Unit tests for Hub Credential Vault adapters (Memory, AES-256-GCM EncryptedFile,
// macOS Keychain wrapper with mocked /usr/bin/security, and FallbackCredentialVault).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { join } from 'node:path'
import {
  EncryptedFileVault,
  FallbackCredentialVault,
  MacKeychainVault,
  MemoryCredentialVault,
  createCredentialVault,
  normalizeVaultIntegrationId,
} from '../../src/adapters/vault/index.ts'
import { tempDir } from '../support/tmp.ts'

test('MemoryCredentialVault isolates records and rejects invalid IDs', async () => {
  const vault = new MemoryCredentialVault()
  assert.equal(vault.backend, 'memory')
  assert.equal(await vault.get('alpha'), null)
  assert.equal(await vault.has('alpha'), false)

  await vault.set('Alpha', {
    accessToken: 'tok-a',
    refreshToken: 'ref-a',
    accountLabel: 'Alice',
    expiresAt: 1_000,
    updatedAt: 500,
    extra: { tenant: 't1' },
  })
  const got = await vault.get('alpha')
  assert.equal(got?.accessToken, 'tok-a')
  if (got?.extra) got.extra.tenant = 'mutated'
  assert.equal((await vault.get('alpha'))?.extra?.tenant, 't1')

  const summary = await vault.summarize('alpha', 2_000)
  assert.deepEqual(summary, {
    configured: true,
    backend: 'memory',
    expiresAt: 1_000,
    expired: true,
    hasRefreshToken: true,
    accountLabel: 'Alice',
    updatedAt: 500,
  })
  assert.deepEqual(await vault.listIds(), ['alpha'])
  assert.equal(await vault.delete('alpha'), true)
  assert.equal(await vault.delete('alpha'), false)
  assert.deepEqual(await vault.summarize('alpha'), { configured: false, backend: 'memory' })

  assert.throws(() => normalizeVaultIntegrationId('../escape'), /invalid vault/)
  assert.throws(() => normalizeVaultIntegrationId('a..b'), /invalid vault/)
  assert.throws(() => normalizeVaultIntegrationId('bad id with spaces'), /invalid vault/)
})

test('EncryptedFileVault encrypts with AES-256-GCM, enforces 0600 perms and AAD binding', async () => {
  const dir = tempDir('sa-vault-file-')
  const vault = new EncryptedFileVault({ vaultDir: dir })
  assert.equal(vault.backend, 'file')

  const secretToken = 'super-secret-oauth-access-token-12345'
  const secretRefresh = 'super-secret-oauth-refresh-token-67890'
  await vault.set('slack-a', {
    accessToken: secretToken,
    refreshToken: secretRefresh,
    scope: 'chat:write',
    accountId: 'U123',
    expiresAt: 9_999_999_999_000,
    updatedAt: 100,
  })
  await vault.set('slack-b', {
    accessToken: 'other-token',
    updatedAt: 100,
  })

  // Strict file permissions on POSIX
  const keyPath = join(dir, '.vault.key')
  const encAPath = join(dir, 'slack-a.enc')
  assert.ok(existsSync(keyPath))
  assert.ok(existsSync(encAPath))
  assert.equal(statSync(keyPath).mode & 0o777, 0o600)
  assert.equal(statSync(encAPath).mode & 0o777, 0o600)

  // Raw ciphertext file must never expose plaintext tokens
  const rawEnc = readFileSync(encAPath, 'utf8')
  assert.ok(!rawEnc.includes(secretToken))
  assert.ok(!rawEnc.includes(secretRefresh))

  // Round-trip & summary
  const read = await vault.get('slack-a')
  assert.equal(read?.accessToken, secretToken)
  assert.equal(read?.refreshToken, secretRefresh)
  assert.deepEqual(await vault.listIds(), ['slack-a', 'slack-b'])
  assert.equal((await vault.summarize('slack-a', 1_000)).expired, false)

  // Cross-ID file swap must fail AAD verification
  const swappedPath = join(dir, 'slack-swap.enc')
  copyFileSync(encAPath, swappedPath)
  await assert.rejects(() => vault.get('slack-swap'))

  // Ciphertext tampering must fail GCM auth tag verification
  const parsed = JSON.parse(rawEnc) as { ciphertext: string; [k: string]: unknown }
  const buf = Buffer.from(parsed.ciphertext, 'base64')
  buf[0] ^= 0xff
  writeFileSync(
    join(dir, 'slack-a.enc'),
    JSON.stringify({ ...parsed, ciphertext: buf.toString('base64') }),
  )
  await assert.rejects(() => vault.get('slack-a'))

  // Delete removes file cleanly
  assert.equal(await vault.delete('slack-b'), true)
  assert.equal(existsSync(join(dir, 'slack-b.enc')), false)
  assert.equal(await vault.delete('slack-b'), false)
  await assert.rejects(() => vault.get('../etc/passwd'), /invalid vault/)
})

function parseSecurityInteractiveLine(line: string): string[] {
  const tokens: string[] = []
  let i = 0
  const trimmed = line.trim()
  while (i < trimmed.length) {
    while (i < trimmed.length && /\s/.test(trimmed[i])) i += 1
    if (i >= trimmed.length) break
    let token = ''
    if (trimmed[i] === '"') {
      i += 1
      while (i < trimmed.length && trimmed[i] !== '"') {
        if (trimmed[i] === '\\' && i + 1 < trimmed.length) {
          i += 1
        }
        token += trimmed[i]
        i += 1
      }
      assert.equal(trimmed[i], '"', 'unterminated quoted argument in security -i stdin')
      i += 1
    } else {
      while (i < trimmed.length && !/\s/.test(trimmed[i])) {
        token += trimmed[i]
        i += 1
      }
    }
    tokens.push(token)
  }
  return tokens
}

test('MacKeychainVault passes secrets via stdin to security -i with hub-scoped service and non-secret index', async () => {
  const dir = tempDir('sa-vault-kc-')
  const store = new Map<string, string>()
  const calls: Array<{ args: string[]; stdin?: string }> = []

  const vault = new MacKeychainVault({
    vaultDir: dir,
    execSecurity: async (args, opts) => {
      calls.push({ args: [...args], stdin: opts?.stdin })
      if (args.length === 1 && args[0] === '-i') {
        assert.ok(opts?.stdin, 'security -i must receive command via stdin')
        const tokens = parseSecurityInteractiveLine(opts.stdin)
        assert.equal(tokens[0], 'add-generic-password')
        assert.ok(tokens.includes('-U'))
        const sIdx = tokens.indexOf('-s')
        const aIdx = tokens.indexOf('-a')
        const wIdx = tokens.indexOf('-w')
        const key = `${tokens[sIdx + 1]}:${tokens[aIdx + 1]}`
        store.set(key, tokens[wIdx + 1])
        return { exitCode: 0, stdout: '', stderr: '' }
      }
      const [cmd] = args
      const sIdx = args.indexOf('-s')
      const aIdx = args.indexOf('-a')
      const key = `${args[sIdx + 1]}:${args[aIdx + 1]}`
      if (cmd === 'find-generic-password') {
        const val = store.get(key)
        if (!val)
          return {
            exitCode: 44,
            stdout: '',
            stderr: 'The specified item could not be found in the keychain.',
          }
        return { exitCode: 0, stdout: `${val}\n`, stderr: '' }
      }
      if (cmd === 'delete-generic-password') {
        const existed = store.delete(key)
        return existed
          ? { exitCode: 0, stdout: '', stderr: '' }
          : { exitCode: 44, stdout: '', stderr: 'could not be found' }
      }
      return { exitCode: 1, stdout: '', stderr: 'unsupported' }
    },
  })

  assert.match(vault.serviceName, /^superagent\.vault\.[0-9a-f]{12}$/)
  assert.equal(await vault.get('my-bot'), null)

  const token = 'kc-secret-token-xyz'
  const record = { accessToken: token, updatedAt: 42 }
  const encodedPayload = Buffer.from(JSON.stringify(record), 'utf8').toString('base64')
  await vault.set('my-bot', record)
  const addCall = calls.find((c) => c.args.length === 1 && c.args[0] === '-i')
  assert.ok(addCall)
  assert.deepEqual(addCall.args, ['-i'])
  assert.ok(addCall.stdin?.includes(vault.serviceName))
  for (const arg of addCall.args) {
    assert.ok(!arg.includes(token), 'raw token must never appear in argv')
    assert.ok(!arg.includes(encodedPayload), 'base64 token payload must never appear in argv')
  }

  // Index file must ONLY contain IDs, never tokens
  const indexRaw = readFileSync(join(dir, 'keychain-index.json'), 'utf8')
  assert.deepEqual(JSON.parse(indexRaw), { ids: ['my-bot'] })
  assert.ok(!indexRaw.includes(token))

  assert.equal((await vault.get('my-bot'))?.accessToken, token)
  assert.deepEqual(await vault.listIds(), ['my-bot'])
  assert.equal(await vault.delete('my-bot'), true)
  assert.equal(await vault.get('my-bot'), null)
  assert.deepEqual(await vault.listIds(), [])
})

test('MacKeychainVault quotes custom serviceName safely, rejects control chars, and keeps secrets out of argv via createCredentialVault', async () => {
  const dir = tempDir('sa-vault-kc-quote-')
  const store = new Map<string, string>()

  const customService = 'superagent "vault" \\ with spaces'
  const vault = new MacKeychainVault({
    vaultDir: dir,
    serviceName: customService,
    execSecurity: async (args, opts) => {
      if (args.length === 1 && args[0] === '-i') {
        assert.ok(opts?.stdin)
        const tokens = parseSecurityInteractiveLine(opts.stdin)
        assert.equal(tokens[0], 'add-generic-password')
        const sIdx = tokens.indexOf('-s')
        const aIdx = tokens.indexOf('-a')
        const wIdx = tokens.indexOf('-w')
        store.set(`${tokens[sIdx + 1]}:${tokens[aIdx + 1]}`, tokens[wIdx + 1])
        return { exitCode: 0, stdout: '', stderr: '' }
      }
      if (args[0] === 'find-generic-password') {
        const key = `${args[args.indexOf('-s') + 1]}:${args[args.indexOf('-a') + 1]}`
        const val = store.get(key)
        return val
          ? { exitCode: 0, stdout: `${val}\n`, stderr: '' }
          : { exitCode: 44, stdout: '', stderr: 'could not be found' }
      }
      return { exitCode: 1, stdout: '', stderr: 'unsupported' }
    },
  })

  await vault.set('quoted-bot', { accessToken: 'quoted-secret', updatedAt: 100 })
  assert.equal((await vault.get('quoted-bot'))?.accessToken, 'quoted-secret')

  // Control characters / newlines in serviceName must be rejected before calling execSecurity.
  for (const badService of ['bad\nservice', 'bad\rservice', 'bad\0service']) {
    let called = false
    const badVault = new MacKeychainVault({
      vaultDir: dir,
      serviceName: badService,
      execSecurity: async () => {
        called = true
        return { exitCode: 0, stdout: '', stderr: '' }
      },
    })
    await assert.rejects(
      () => badVault.set('bot-a', { accessToken: 'tok', updatedAt: 1 }),
      /control characters/,
    )
    assert.equal(called, false)
  }

  // Verify createCredentialVault on darwin never leaks secret markers in argv.
  const capturedCalls: Array<{ args: string[]; hasStdin: boolean }> = []
  const darwinVault = createCredentialVault({
    vaultDir: tempDir('sa-vault-darwin-'),
    mode: 'auto',
    platform: 'darwin',
    execSecurity: async (args, opts) => {
      capturedCalls.push({ args: [...args], hasStdin: Boolean(opts?.stdin) })
      return { exitCode: 0, stdout: '', stderr: '' }
    },
  })
  const accessMarker = 'INERT_TEST_MARKER_ACCESS_TOKEN'
  const refreshMarker = 'INERT_TEST_MARKER_REFRESH_TOKEN'
  await darwinVault.set('demo-integration', {
    accessToken: accessMarker,
    refreshToken: refreshMarker,
    updatedAt: 1_700_000_000_000,
  })
  assert.equal(capturedCalls.length, 1)
  assert.deepEqual(capturedCalls[0].args, ['-i'])
  assert.equal(capturedCalls[0].hasStdin, true)
  for (const arg of capturedCalls[0].args) {
    assert.ok(!arg.includes(accessMarker))
    assert.ok(!arg.includes(refreshMarker))
    const decoded = Buffer.from(arg, 'base64').toString('utf8')
    assert.ok(!decoded.includes(accessMarker))
    assert.ok(!decoded.includes(refreshMarker))
  }
})

test('FallbackCredentialVault falls back cleanly to EncryptedFileVault on Keychain failure and stderr-only security -i error', async () => {
  const dir = tempDir('sa-vault-fb-')
  const logs: Array<Record<string, unknown>> = []
  const failingPrimary = new MacKeychainVault({
    vaultDir: dir,
    execSecurity: async () => ({ exitCode: 36, stdout: '', stderr: 'errSecInteractionNotAllowed' }),
  })
  const fallback = new EncryptedFileVault({ vaultDir: dir })
  const vault = new FallbackCredentialVault(failingPrimary, fallback, (e) => logs.push(e))

  assert.equal(vault.backend, 'keychain')
  await vault.set('demo', { accessToken: 'fb-tok', updatedAt: 7 })
  assert.equal(vault.backend, 'file')
  assert.equal(logs.length, 1)
  assert.equal(logs[0].kind, 'vault.keychain_fallback')
  assert.equal((await vault.get('demo'))?.accessToken, 'fb-tok')
  assert.equal(existsSync(join(dir, 'demo.enc')), true)
  assert.equal(await vault.delete('demo'), true)

  // security -i may exit 0 while reporting a subcommand error on stderr; fallback must still trigger.
  const dir2 = tempDir('sa-vault-fb-stderr-')
  const logs2: Array<Record<string, unknown>> = []
  const stderrOnlyPrimary = new MacKeychainVault({
    vaultDir: dir2,
    execSecurity: async () => ({
      exitCode: 0,
      stdout: '',
      stderr: 'security: SecKeychainItemCreateFromContent: User interaction is not allowed.\n',
    }),
  })
  const vault2 = new FallbackCredentialVault(
    stderrOnlyPrimary,
    new EncryptedFileVault({ vaultDir: dir2 }),
    (e) => logs2.push(e),
  )
  await vault2.set('demo-stderr', { accessToken: 'fb-stderr-tok', updatedAt: 8 })
  assert.equal(vault2.backend, 'file')
  assert.equal(logs2.length, 1)
  assert.equal(logs2[0].kind, 'vault.keychain_fallback')
  assert.equal((await vault2.get('demo-stderr'))?.accessToken, 'fb-stderr-tok')

  const factoryVault = createCredentialVault({ vaultDir: dir, mode: 'file' })
  assert.equal(factoryVault.backend, 'file')
})

test('EncryptedFileVault handles concurrent set and get on an empty directory with one key file and no leftover temp files', async () => {
  const dir = tempDir('sa-vault-file-conc-')
  const vault = new EncryptedFileVault({ vaultDir: dir })

  const ids = Array.from({ length: 25 }, (_, i) => `svc-${String(i).padStart(2, '0')}`)
  // Mix concurrent sets and gets against an uninitialized vault directory.
  await Promise.all([
    ...ids.map((id, i) =>
      vault.set(id, {
        accessToken: `tok-${id}`,
        refreshToken: `ref-${id}`,
        updatedAt: 1_000 + i,
      }),
    ),
    ...ids.map((id) => vault.get(id)),
  ])

  // Verify single key file with 0600 permissions and no leftover temp files.
  const files = readdirSync(dir)
  assert.ok(files.includes('.vault.key'))
  assert.equal(
    files.filter((f) => f.includes('.tmp-')).length,
    0,
    'no temporary files should remain after concurrent writes',
  )
  assert.equal(statSync(join(dir, '.vault.key')).mode & 0o777, 0o600)
  assert.equal(statSync(dir).mode & 0o777, 0o700)

  // Every written record must decrypt cleanly with the shared master key.
  const loaded = await Promise.all(ids.map((id) => vault.get(id)))
  for (let i = 0; i < ids.length; i += 1) {
    assert.equal(loaded[i]?.accessToken, `tok-${ids[i]}`)
    assert.equal(loaded[i]?.refreshToken, `ref-${ids[i]}`)
  }
  assert.deepEqual(await vault.listIds(), ids)
  assert.equal(await vault.has(ids[0]), true)
  assert.equal(await vault.has('missing-id'), false)
})

test('MacKeychainVault serializes concurrent set and delete updates to keychain-index.json', async () => {
  const dir = tempDir('sa-vault-kc-conc-')
  const store = new Map<string, string>()

  const vault = new MacKeychainVault({
    vaultDir: dir,
    execSecurity: async (args, opts) => {
      // Simulate variable async subprocess latency so index updates overlap without serialization.
      await new Promise((r) => setTimeout(r, Math.floor(Math.random() * 5)))
      if (args.length === 1 && args[0] === '-i') {
        assert.ok(opts?.stdin)
        const tokens = parseSecurityInteractiveLine(opts.stdin)
        assert.equal(tokens[0], 'add-generic-password')
        const sIdx = tokens.indexOf('-s')
        const aIdx = tokens.indexOf('-a')
        const wIdx = tokens.indexOf('-w')
        store.set(`${tokens[sIdx + 1]}:${tokens[aIdx + 1]}`, tokens[wIdx + 1])
        return { exitCode: 0, stdout: '', stderr: '' }
      }
      const [cmd] = args
      const sIdx = args.indexOf('-s')
      const aIdx = args.indexOf('-a')
      const key = `${args[sIdx + 1]}:${args[aIdx + 1]}`
      if (cmd === 'find-generic-password') {
        const val = store.get(key)
        if (!val) return { exitCode: 44, stdout: '', stderr: 'could not be found' }
        return { exitCode: 0, stdout: `${val}\n`, stderr: '' }
      }
      if (cmd === 'delete-generic-password') {
        const existed = store.delete(key)
        return existed
          ? { exitCode: 0, stdout: '', stderr: '' }
          : { exitCode: 44, stdout: '', stderr: 'could not be found' }
      }
      return { exitCode: 1, stdout: '', stderr: 'unsupported' }
    },
  })

  const toKeep = Array.from({ length: 15 }, (_, i) => `keep-${String(i).padStart(2, '0')}`)
  const toDelete = Array.from({ length: 10 }, (_, i) => `drop-${String(i).padStart(2, '0')}`)

  // Seed drop-* concurrently alongside some keep-* entries.
  await Promise.all(
    toDelete.map((id) => vault.set(id, { accessToken: `tok-${id}`, updatedAt: 100 })),
  )

  // Concurrently add all keep-* entries and delete all drop-* entries.
  await Promise.all([
    ...toKeep.map((id) => vault.set(id, { accessToken: `tok-${id}`, updatedAt: 200 })),
    ...toDelete.map((id) => vault.delete(id)),
  ])

  const indexRaw = readFileSync(join(dir, 'keychain-index.json'), 'utf8')
  assert.deepEqual(JSON.parse(indexRaw), { ids: toKeep })
  assert.deepEqual(await vault.listIds(), toKeep)
  assert.equal(statSync(join(dir, 'keychain-index.json')).mode & 0o777, 0o600)
  assert.equal(
    readdirSync(dir).filter((f) => f.includes('.tmp-')).length,
    0,
    'no temporary index files should remain',
  )
})

test('EncryptedFileVault serializes same-ID concurrent set/set and set/delete in FIFO order', async () => {
  const dir = tempDir('sa-vault-file-same-id-')
  const vault = new EncryptedFileVault({ vaultDir: dir })

  // 1. Concurrent same-ID set/set (including mixed-case alias) must preserve last-writer-wins FIFO order.
  const totalWrites = 25
  await Promise.all(
    Array.from({ length: totalWrites }, (_, i) =>
      vault.set(i % 2 === 0 ? 'Shared-Id' : 'shared-id', {
        accessToken: `tok-v${i}`,
        updatedAt: 1_000 + i,
      }),
    ),
  )
  const afterSets = await vault.get('shared-id')
  assert.equal(afterSets?.accessToken, `tok-v${totalWrites - 1}`)
  assert.equal(afterSets?.updatedAt, 1_000 + totalWrites - 1)
  assert.equal(statSync(join(dir, 'shared-id.enc')).mode & 0o777, 0o600)

  // 2. Concurrent set followed by delete must not resurrect the file or throw ENOENT.
  for (let round = 0; round < 10; round += 1) {
    const [, deleted] = await Promise.all([
      vault.set('shared-id', { accessToken: `transient-${round}`, updatedAt: 2_000 + round }),
      vault.delete('shared-id'),
    ])
    assert.equal(deleted, true)
    assert.equal(await vault.get('shared-id'), null)
    assert.equal(existsSync(join(dir, 'shared-id.enc')), false)
  }

  // 3. Concurrent delete followed by set must preserve the newly written record.
  await vault.set('shared-id', { accessToken: 'before-delete', updatedAt: 3_000 })
  const [deletedBeforeSet] = await Promise.all([
    vault.delete('shared-id'),
    vault.set('shared-id', { accessToken: 'after-delete', updatedAt: 3_001 }),
  ])
  assert.equal(deletedBeforeSet, true)
  assert.equal((await vault.get('shared-id'))?.accessToken, 'after-delete')
  assert.equal(
    readdirSync(dir).filter((f) => f.includes('.tmp-')).length,
    0,
    'no temporary files should remain after same-ID races',
  )
})

test('EncryptedFileVault concurrent instances on an empty dir share one .vault.key via link without overwriting', async () => {
  const dir = tempDir('sa-vault-file-multiproc-')
  const vaultA = new EncryptedFileVault({ vaultDir: dir })
  const vaultB = new EncryptedFileVault({ vaultDir: dir })
  const vaultC = new EncryptedFileVault({ vaultDir: dir })

  await Promise.all([
    vaultA.set('inst-a', { accessToken: 'tok-a', updatedAt: 1 }),
    vaultB.set('inst-b', { accessToken: 'tok-b', updatedAt: 2 }),
    vaultC.set('inst-c', { accessToken: 'tok-c', updatedAt: 3 }),
  ])

  // Every instance must be able to decrypt records written by the other instances.
  assert.equal((await vaultA.get('inst-b'))?.accessToken, 'tok-b')
  assert.equal((await vaultB.get('inst-c'))?.accessToken, 'tok-c')
  assert.equal((await vaultC.get('inst-a'))?.accessToken, 'tok-a')
  assert.equal(statSync(join(dir, '.vault.key')).mode & 0o777, 0o600)
  assert.equal(
    readdirSync(dir).filter((f) => f.includes('.tmp-')).length,
    0,
    'no temporary key files should remain after link race',
  )
})

test('MacKeychainVault serializes same-ID execSecurity + updateIndex and propagates non-ENOENT index errors', async () => {
  const dir = tempDir('sa-vault-kc-same-id-')
  const store = new Map<string, string>()
  const opOrder: string[] = []
  let addCount = 0

  const vault = new MacKeychainVault({
    vaultDir: dir,
    execSecurity: async (args, opts) => {
      if (args.length === 1 && args[0] === '-i') {
        assert.ok(opts?.stdin)
        const tokens = parseSecurityInteractiveLine(opts.stdin)
        assert.equal(tokens[0], 'add-generic-password')
        const callNum = ++addCount
        // Make the first write deliberately slower so unsynchronized calls would finish out of order.
        await new Promise((r) => setTimeout(r, callNum === 1 ? 25 : 2))
        const sIdx = tokens.indexOf('-s')
        const aIdx = tokens.indexOf('-a')
        const wIdx = tokens.indexOf('-w')
        store.set(`${tokens[sIdx + 1]}:${tokens[aIdx + 1]}`, tokens[wIdx + 1])
        opOrder.push(`add#${callNum}`)
        return { exitCode: 0, stdout: '', stderr: '' }
      }
      const [cmd] = args
      const sIdx = args.indexOf('-s')
      const aIdx = args.indexOf('-a')
      const key = `${args[sIdx + 1]}:${args[aIdx + 1]}`
      if (cmd === 'find-generic-password') {
        const val = store.get(key)
        if (!val) return { exitCode: 44, stdout: '', stderr: 'could not be found' }
        return { exitCode: 0, stdout: `${val}\n`, stderr: '' }
      }
      if (cmd === 'delete-generic-password') {
        await new Promise((r) => setTimeout(r, 2))
        const existed = store.delete(key)
        opOrder.push('delete')
        return existed
          ? { exitCode: 0, stdout: '', stderr: '' }
          : { exitCode: 44, stdout: '', stderr: 'could not be found' }
      }
      return { exitCode: 1, stdout: '', stderr: 'unsupported' }
    },
  })

  // Same-ID set(v1) -> set(v2) -> delete must execute in strict FIFO order.
  const [, , deleted] = await Promise.all([
    vault.set('bot-a', { accessToken: 'tok-v1', updatedAt: 1 }),
    vault.set('bot-a', { accessToken: 'tok-v2', updatedAt: 2 }),
    vault.delete('bot-a'),
  ])
  assert.deepEqual(opOrder, ['add#1', 'add#2', 'delete'])
  assert.equal(deleted, true)
  assert.equal(await vault.get('bot-a'), null)
  assert.deepEqual(await vault.listIds(), [])

  // Non-ENOENT errors when reading keychain-index.json must propagate instead of returning [].
  const badDir = tempDir('sa-vault-kc-bad-idx-')
  mkdirSync(join(badDir, 'keychain-index.json'))
  const badVault = new MacKeychainVault({
    vaultDir: badDir,
    execSecurity: async () => ({ exitCode: 0, stdout: '', stderr: '' }),
  })
  await assert.rejects(() => badVault.listIds())
})
