// AES-256-GCM encrypted file CredentialVault (`<vaultDir>/<integrationId>.enc`, mode 0600).
// Binds each ciphertext to `sa-vault-v1:<integrationId>` via AAD so files cannot be swapped
// across integrations. Zero `hub` imports (ADR-0001).
import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto'
import {
  chmodSync,
  closeSync,
  existsSync,
  mkdirSync,
  openSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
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

function writeFileAtomic0600(targetPath: string, content: string): void {
  const tmpPath = `${targetPath}.tmp-${process.pid}-${randomBytes(6).toString('hex')}`
  const fd = openSync(tmpPath, 'w', 0o600)
  try {
    writeFileSync(fd, content, 'utf8')
  } finally {
    closeSync(fd)
  }
  chmodSync(tmpPath, 0o600)
  renameSync(tmpPath, targetPath)
  chmodSync(targetPath, 0o600)
}

export interface EncryptedFileVaultOptions {
  vaultDir: string
  masterKey?: Buffer
}

export class EncryptedFileVault implements CredentialVault {
  readonly backend: VaultBackendKind = 'file'
  private readonly vaultDir: string
  private key?: Buffer

  constructor(opts: EncryptedFileVaultOptions) {
    this.vaultDir = resolve(opts.vaultDir)
    if (opts.masterKey) {
      if (opts.masterKey.byteLength !== 32) {
        throw new Error('EncryptedFileVault masterKey must be exactly 32 bytes')
      }
      this.key = Buffer.from(opts.masterKey)
    }
  }

  private ensureDir(): void {
    mkdirSync(this.vaultDir, { recursive: true, mode: 0o700 })
    chmodSync(this.vaultDir, 0o700)
  }

  private loadOrCreateKey(): Buffer {
    if (this.key) return this.key
    this.ensureDir()
    const keyPath = join(this.vaultDir, KEY_FILE_NAME)
    if (existsSync(keyPath)) {
      const buf = Buffer.from(readFileSync(keyPath, 'utf8').trim(), 'base64')
      if (buf.byteLength !== 32) {
        throw new Error(`vault key file ${keyPath} is corrupted (expected 32 bytes)`)
      }
      this.key = buf
      return buf
    }
    const generated = randomBytes(32)
    writeFileAtomic0600(keyPath, `${generated.toString('base64')}\n`)
    this.key = generated
    return generated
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
    if (!existsSync(filePath)) return null
    const raw = JSON.parse(readFileSync(filePath, 'utf8')) as Partial<EncryptedEnvelope>
    if (
      raw.v !== ENVELOPE_VERSION ||
      raw.alg !== ALGORITHM ||
      typeof raw.iv !== 'string' ||
      typeof raw.tag !== 'string' ||
      typeof raw.ciphertext !== 'string'
    ) {
      throw new Error(`corrupted vault envelope for "${id}"`)
    }
    const key = this.loadOrCreateKey()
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
    const key = this.loadOrCreateKey()
    this.ensureDir()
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
    writeFileAtomic0600(filePath, `${JSON.stringify(envelope, null, 2)}\n`)
  }

  async delete(integrationId: string): Promise<boolean> {
    const { filePath } = this.recordPath(integrationId)
    if (!existsSync(filePath)) return false
    rmSync(filePath, { force: true })
    return true
  }

  async has(integrationId: string): Promise<boolean> {
    const { filePath } = this.recordPath(integrationId)
    return existsSync(filePath)
  }

  async summarize(integrationId: string, now = Date.now()): Promise<VaultCredentialSummary> {
    return summarizeVaultRecord(await this.get(integrationId), this.backend, now)
  }

  async listIds(): Promise<string[]> {
    if (!existsSync(this.vaultDir)) return []
    return readdirSync(this.vaultDir)
      .filter((name) => !name.startsWith('.') && name.endsWith(ENC_SUFFIX))
      .map((name) => name.slice(0, -ENC_SUFFIX.length))
      .sort()
  }
}
