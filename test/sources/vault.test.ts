// Unit tests for Hub Credential Vault adapters (Memory, AES-256-GCM EncryptedFile,
// macOS Keychain wrapper with mocked /usr/bin/security, and FallbackCredentialVault).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  copyFileSync,
  existsSync,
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

test('MacKeychainVault uses /usr/bin/security args with hub-scoped service and non-secret index', async () => {
  const dir = tempDir('sa-vault-kc-')
  const store = new Map<string, string>()
  const calls: string[][] = []

  const vault = new MacKeychainVault({
    vaultDir: dir,
    execSecurity: async (args) => {
      calls.push(args)
      const [cmd] = args
      const sIdx = args.indexOf('-s')
      const aIdx = args.indexOf('-a')
      const key = `${args[sIdx + 1]}:${args[aIdx + 1]}`
      if (cmd === 'add-generic-password') {
        const wIdx = args.indexOf('-w')
        store.set(key, args[wIdx + 1])
        return { exitCode: 0, stdout: '', stderr: '' }
      }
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
  await vault.set('my-bot', { accessToken: token, updatedAt: 42 })
  const addCall = calls.find((c) => c[0] === 'add-generic-password')
  assert.ok(addCall)
  assert.ok(addCall.includes('-U'))
  assert.ok(addCall.includes(vault.serviceName))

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

test('FallbackCredentialVault falls back cleanly to EncryptedFileVault on Keychain failure', async () => {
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
    execSecurity: async (args) => {
      // Simulate variable async subprocess latency so index updates overlap without serialization.
      await new Promise((r) => setTimeout(r, Math.floor(Math.random() * 5)))
      const [cmd] = args
      const sIdx = args.indexOf('-s')
      const aIdx = args.indexOf('-a')
      const key = `${args[sIdx + 1]}:${args[aIdx + 1]}`
      if (cmd === 'add-generic-password') {
        const wIdx = args.indexOf('-w')
        store.set(key, args[wIdx + 1])
        return { exitCode: 0, stdout: '', stderr: '' }
      }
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
