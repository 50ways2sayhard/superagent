// AES-256-GCM encrypted file CredentialVault (`<vaultDir>/<integrationId>.enc`, mode 0600).
// Binds each ciphertext to `sa-vault-v1:<integrationId>` via AAD so files cannot be swapped
// across integrations. Zero `hub` imports (ADR-0001).
import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto'
import { access, chmod, link, mkdir, open, readdir, readFile, rename, rm } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import {
  summarizeVaultRecord,
  type CredentialVault,
  type VaultBackendKind,
  type VaultCredentialSummary,
  type VaultTokenRecord,
} from '../../domain/vault.ts'
import { normalizeVaultIntegrationId } from './memory-vault.ts'

const KEY_FILE_NAME = '.vault.key'
const ENC_SUFFIX = '.enc'
const ENVELOPE_VERSION = 1
const ALGORITHM = 'aes-256-gcm'

interface EncryptedEnvelope {
  v: 1
  alg: 'aes-256-gcm'
  iv: string
  tag: string
  ciphertext: string
}

function isEnoent(err: unknown): boolean {
  return Boolean(err && typeof err === 'object' && (err as { code?: unknown }).code === 'ENOENT')
}

function isEexist(err: unknown): boolean {
  return Boolean(err && typeof err === 'object' && (err as { code?: unknown }).code === 'EEXIST')
}

function parseKeyFile(raw: string, keyPath: string): Buffer {
  const buf = Buffer.from(raw.trim(), 'base64')
  if (buf.byteLength !== 32) {
    throw new Error(`vault key file ${keyPath} is corrupted (expected 32 bytes)`)
  }
  return buf
}

async function writeFileAtomic0600(targetPath: string, content: string): Promise<void> {
  const tmpPath = `${targetPath}.tmp-${process.pid}-${randomBytes(6).toString('hex')}`
  try {
    const fh = await open(tmpPath, 'wx', 0o600)
    try {
      await fh.writeFile(content, 'utf8')
    } finally {
      await fh.close()
    }
    await chmod(tmpPath, 0o600)
    await rename(tmpPath, targetPath)
  } catch (err) {
    await rm(tmpPath, { force: true }).catch(() => {})
    throw err
  }
}

export interface EncryptedFileVaultOptions {
  vaultDir: string
  masterKey?: Buffer
}

export class EncryptedFileVault implements CredentialVault {
  readonly backend: VaultBackendKind = 'file'
  private readonly vaultDir: string
  private readonly writeQueues = new Map<string, Promise<void>>()
  private key?: Buffer
  private keyPromise?: Promise<Buffer>

  constructor(opts: EncryptedFileVaultOptions) {
    this.vaultDir = resolve(opts.vaultDir)
    if (opts.masterKey) {
      if (opts.masterKey.byteLength !== 32) {
        throw new Error('EncryptedFileVault masterKey must be exactly 32 bytes')
      }
      this.key = Buffer.from(opts.masterKey)
    }
  }

  private async ensureDir(): Promise<void> {
    await mkdir(this.vaultDir, { recursive: true, mode: 0o700 })
    await chmod(this.vaultDir, 0o700)
  }

  private async loadOrCreateKey(): Promise<Buffer> {
    if (this.key) return this.key
    if (this.keyPromise) return this.keyPromise
    const pending = this.loadOrCreateKeyUncached().finally(() => {
      if (this.keyPromise === pending) {
        this.keyPromise = undefined
      }
    })
    this.keyPromise = pending
    return pending
  }

  private async loadOrCreateKeyUncached(): Promise<Buffer> {
    await this.ensureDir()
    const keyPath = join(this.vaultDir, KEY_FILE_NAME)
    try {
      const buf = parseKeyFile(await readFile(keyPath, 'utf8'), keyPath)
      this.key = buf
      return buf
    } catch (err) {
      if (!isEnoent(err)) throw err
    }
    const generated = randomBytes(32)
    const content = `${generated.toString('base64')}\n`
    const tmpPath = `${keyPath}.tmp-${process.pid}-${randomBytes(6).toString('hex')}`
    try {
      const fh = await open(tmpPath, 'wx', 0o600)
      try {
        await fh.writeFile(content, 'utf8')
      } finally {
        await fh.close()
      }
      await chmod(tmpPath, 0o600)
      try {
        await link(tmpPath, keyPath)
      } catch (err) {
        if (!isEexist(err)) throw err
        const existing = parseKeyFile(await readFile(keyPath, 'utf8'), keyPath)
        this.key = existing
        return existing
      }
    } finally {
      await rm(tmpPath, { force: true }).catch(() => {})
    }
    this.key = generated
    return generated
  }

  private enqueueForId<T>(id: string, fn: () => Promise<T>): Promise<T> {
    const prev = this.writeQueues.get(id) ?? Promise.resolve()
    const run = prev.then(fn, fn)
    const tail = run.then(
      () => {},
      () => {},
    )
    this.writeQueues.set(id, tail)
    void tail.finally(() => {
      if (this.writeQueues.get(id) === tail) {
        this.writeQueues.delete(id)
      }
    })
    return run
  }

  private recordPath(integrationId: string): { id: string; filePath: string } {
    const id = normalizeVaultIntegrationId(integrationId)
    return { id, filePath: join(this.vaultDir, `${id}${ENC_SUFFIX}`) }
  }

  private aadFor(id: string): Buffer {
    return Buffer.from(`sa-vault-v1:${id}`, 'utf8')
  }

  async get(integrationId: string): Promise<VaultTokenRecord | null> {
    const { id, filePath } = this.recordPath(integrationId)
    let text: string
    try {
      text = await readFile(filePath, 'utf8')
    } catch (err) {
      if (isEnoent(err)) return null
      throw err
    }
    const raw = JSON.parse(text) as Partial<EncryptedEnvelope>
    if (
      raw.v !== ENVELOPE_VERSION ||
      raw.alg !== ALGORITHM ||
      typeof raw.iv !== 'string' ||
      typeof raw.tag !== 'string' ||
      typeof raw.ciphertext !== 'string'
    ) {
      throw new Error(`corrupted vault envelope for "${id}"`)
    }
    const key = await this.loadOrCreateKey()
    const decipher = createDecipheriv(ALGORITHM, key, Buffer.from(raw.iv, 'base64'))
    decipher.setAAD(this.aadFor(id))
    decipher.setAuthTag(Buffer.from(raw.tag, 'base64'))
    const plain = Buffer.concat([
      decipher.update(Buffer.from(raw.ciphertext, 'base64')),
      decipher.final(),
    ]).toString('utf8')
    return JSON.parse(plain) as VaultTokenRecord
  }

  async set(integrationId: string, record: VaultTokenRecord): Promise<void> {
    const { id, filePath } = this.recordPath(integrationId)
    return this.enqueueForId(id, async () => {
      const key = await this.loadOrCreateKey()
      await this.ensureDir()
      const iv = randomBytes(12)
      const cipher = createCipheriv(ALGORITHM, key, iv)
      cipher.setAAD(this.aadFor(id))
      const ciphertext = Buffer.concat([
        cipher.update(JSON.stringify(record), 'utf8'),
        cipher.final(),
      ])
      const tag = cipher.getAuthTag()
      const envelope: EncryptedEnvelope = {
        v: ENVELOPE_VERSION,
        alg: ALGORITHM,
        iv: iv.toString('base64'),
        tag: tag.toString('base64'),
        ciphertext: ciphertext.toString('base64'),
      }
      await writeFileAtomic0600(filePath, `${JSON.stringify(envelope, null, 2)}\n`)
    })
  }

  async delete(integrationId: string): Promise<boolean> {
    const { id, filePath } = this.recordPath(integrationId)
    return this.enqueueForId(id, async () => {
      try {
        await rm(filePath)
        return true
      } catch (err) {
        if (isEnoent(err)) return false
        throw err
      }
    })
  }

  async has(integrationId: string): Promise<boolean> {
    const { filePath } = this.recordPath(integrationId)
    try {
      await access(filePath)
      return true
    } catch (err) {
      if (isEnoent(err)) return false
      throw err
    }
  }

  async summarize(integrationId: string, now = Date.now()): Promise<VaultCredentialSummary> {
    return summarizeVaultRecord(await this.get(integrationId), this.backend, now)
  }

  async listIds(): Promise<string[]> {
    let entries: string[]
    try {
      entries = await readdir(this.vaultDir)
    } catch (err) {
      if (isEnoent(err)) return []
      throw err
    }
    return entries
      .filter((name) => !name.startsWith('.') && name.endsWith(ENC_SUFFIX))
      .map((name) => name.slice(0, -ENC_SUFFIX.length))
      .sort()
  }
}
