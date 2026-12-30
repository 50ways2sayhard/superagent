// macOS Keychain CredentialVault backed by `/usr/bin/security` plus automatic fallback
// wrapper (`FallbackCredentialVault`) when Keychain is locked or unavailable.
// Stores ONLY a non-secret ID index in `<vaultDir>/keychain-index.json`. Zero `hub` imports.
import { execFile } from 'node:child_process'
import { createHash, randomBytes } from 'node:crypto'
import { chmod, mkdir, open, readFile, rename, rm } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import {
  summarizeVaultRecord,
  type CredentialVault,
  type VaultBackendKind,
  type VaultCredentialSummary,
  type VaultTokenRecord,
} from '../../domain/vault.ts'
import { normalizeVaultIntegrationId } from './memory-vault.ts'

const SECURITY_BIN = '/usr/bin/security'
const INDEX_FILE = 'keychain-index.json'
const DEFAULT_TIMEOUT_MS = 5_000

export type SecurityExecFn = (
  args: string[],
  opts?: { timeoutMs?: number; stdin?: string },
) => Promise<{ exitCode: number; stdout: string; stderr: string }>

export function defaultSecurityExec(
  args: string[],
  opts?: { timeoutMs?: number; stdin?: string },
): Promise<{ exitCode: number; stdout: string; stderr: string }> {
  return new Promise((res) => {
    const child = execFile(
      SECURITY_BIN,
      args,
      { shell: false, timeout: opts?.timeoutMs ?? DEFAULT_TIMEOUT_MS, maxBuffer: 1024 * 1024 },
      (err, stdout, stderr) => {
        if (!err) {
          res({ exitCode: 0, stdout: String(stdout ?? ''), stderr: String(stderr ?? '') })
          return
        }
        const rawCode = (err as { code?: unknown }).code
        const exitCode = typeof rawCode === 'number' ? rawCode : 1
        res({
          exitCode,
          stdout: String(stdout ?? ''),
          stderr: String(stderr ?? '') || err.message,
        })
      },
    )
    if (opts?.stdin !== undefined && child.stdin) {
      child.stdin.on('error', () => {})
      child.stdin.end(opts.stdin)
    }
  })
}

function hasControlChar(value: string): boolean {
  for (let i = 0; i < value.length; i += 1) {
    const code = value.charCodeAt(i)
    if (code <= 0x1f || code === 0x7f) return true
  }
  return false
}

function quoteSecurityInteractiveArg(value: string, label: string): string {
  if (hasControlChar(value)) {
    throw new Error(`invalid keychain ${label}: control characters are not allowed`)
  }
  const escaped = value.replace(/\\/g, '\\\\').replace(/"/g, '\\"')
  return `"${escaped}"`
}

function isNotFound(res: { exitCode: number; stderr: string }): boolean {
  return res.exitCode === 44 || /could not be found/i.test(res.stderr)
}

function isEnoent(err: unknown): boolean {
  return Boolean(err && typeof err === 'object' && (err as { code?: unknown }).code === 'ENOENT')
}

export interface MacKeychainVaultOptions {
  vaultDir: string
  serviceName?: string
  execSecurity?: SecurityExecFn
}

export class MacKeychainVault implements CredentialVault {
  readonly backend: VaultBackendKind = 'keychain'
  readonly serviceName: string
  private readonly vaultDir: string
  private readonly execSecurity: SecurityExecFn
  private readonly opQueues = new Map<string, Promise<void>>()
  private indexQueue: Promise<void> = Promise.resolve()

  constructor(opts: MacKeychainVaultOptions) {
    this.vaultDir = resolve(opts.vaultDir)
    const digest = createHash('sha256').update(this.vaultDir).digest('hex').slice(0, 12)
    this.serviceName = opts.serviceName ?? `superagent.vault.${digest}`
    this.execSecurity = opts.execSecurity ?? defaultSecurityExec
  }

  private indexPath(): string {
    return join(this.vaultDir, INDEX_FILE)
  }

  private async readIndex(): Promise<string[]> {
    const p = this.indexPath()
    let raw: string
    try {
      raw = await readFile(p, 'utf8')
    } catch (err) {
      if (isEnoent(err)) return []
      throw err
    }
    const parsed = JSON.parse(raw) as { ids?: unknown }
    if (!Array.isArray(parsed.ids)) return []
    return [...new Set(parsed.ids.filter((x): x is string => typeof x === 'string'))].sort()
  }

  private async writeIndex(ids: readonly string[]): Promise<void> {
    await mkdir(this.vaultDir, { recursive: true, mode: 0o700 })
    const p = this.indexPath()
    const unique = [...new Set(ids)].sort()
    const content = `${JSON.stringify({ ids: unique }, null, 2)}\n`
    const tmpPath = `${p}.tmp-${process.pid}-${randomBytes(6).toString('hex')}`
    try {
      const fh = await open(tmpPath, 'wx', 0o600)
      try {
        await fh.writeFile(content, 'utf8')
      } finally {
        await fh.close()
      }
      await chmod(tmpPath, 0o600)
      await rename(tmpPath, p)
    } catch (err) {
      await rm(tmpPath, { force: true }).catch(() => {})
      throw err
    }
  }

  private enqueueForId<T>(id: string, fn: () => Promise<T>): Promise<T> {
    const prev = this.opQueues.get(id) ?? Promise.resolve()
    const run = prev.then(fn, fn)
    const tail = run.then(
      () => {},
      () => {},
    )
    this.opQueues.set(id, tail)
    void tail.finally(() => {
      if (this.opQueues.get(id) === tail) {
        this.opQueues.delete(id)
      }
    })
    return run
  }

  private updateIndex(mutator: (ids: string[]) => string[] | null): Promise<void> {
    const run = async (): Promise<void> => {
      const ids = await this.readIndex()
      const next = mutator(ids)
      if (next !== null) {
        await this.writeIndex(next)
      }
    }
    const nextTask = this.indexQueue.then(run, run)
    this.indexQueue = nextTask.catch(() => {})
    return nextTask
  }

  async get(integrationId: string): Promise<VaultTokenRecord | null> {
    const id = normalizeVaultIntegrationId(integrationId)
    const res = await this.execSecurity([
      'find-generic-password',
      '-s',
      this.serviceName,
      '-a',
      id,
      '-w',
    ])
    if (res.exitCode !== 0) {
      if (isNotFound(res)) return null
      throw new Error(
        `keychain read failed (exit=${res.exitCode}): ${res.stderr.trim() || 'unknown error'}`,
      )
    }
    const raw = res.stdout.trim()
    if (!raw) return null
    const json = Buffer.from(raw, 'base64').toString('utf8')
    return JSON.parse(json) as VaultTokenRecord
  }

  async set(integrationId: string, record: VaultTokenRecord): Promise<void> {
    const id = normalizeVaultIntegrationId(integrationId)
    const quotedService = quoteSecurityInteractiveArg(this.serviceName, 'service name')
    const quotedId = quoteSecurityInteractiveArg(id, 'account id')
    return this.enqueueForId(id, async () => {
      const payload = Buffer.from(JSON.stringify(record), 'utf8').toString('base64')
      const stdin = `add-generic-password -U -s ${quotedService} -a ${quotedId} -w ${payload}\n`
      const res = await this.execSecurity(['-i'], { stdin })
      const stderr = res.stderr.trim()
      if (res.exitCode !== 0 || stderr.length > 0) {
        throw new Error(
          `keychain write failed (exit=${res.exitCode}): ${stderr || 'unknown error'}`,
        )
      }
      await this.updateIndex((ids) => (ids.includes(id) ? null : [...ids, id]))
    })
  }

  async delete(integrationId: string): Promise<boolean> {
    const id = normalizeVaultIntegrationId(integrationId)
    return this.enqueueForId(id, async () => {
      const res = await this.execSecurity([
        'delete-generic-password',
        '-s',
        this.serviceName,
        '-a',
        id,
      ])
      let existed = res.exitCode === 0
      if (res.exitCode !== 0) {
        if (isNotFound(res)) existed = false
        else
          throw new Error(
            `keychain delete failed (exit=${res.exitCode}): ${res.stderr.trim() || 'unknown error'}`,
          )
      }
      await this.updateIndex((ids) => (ids.includes(id) ? ids.filter((x) => x !== id) : null))
      return existed
    })
  }

  async has(integrationId: string): Promise<boolean> {
    return (await this.get(integrationId)) !== null
  }

  async summarize(integrationId: string, now = Date.now()): Promise<VaultCredentialSummary> {
    return summarizeVaultRecord(await this.get(integrationId), this.backend, now)
  }

  async listIds(): Promise<string[]> {
    await this.indexQueue
    return this.readIndex()
  }
}

export class FallbackCredentialVault implements CredentialVault {
  private fallenBack = false
  private readonly primary: CredentialVault
  private readonly fallback: CredentialVault
  private readonly log?: (entry: Record<string, unknown>) => void

  constructor(
    primary: CredentialVault,
    fallback: CredentialVault,
    log?: (entry: Record<string, unknown>) => void,
  ) {
    this.primary = primary
    this.fallback = fallback
    this.log = log
  }

  get backend(): VaultBackendKind {
    return this.fallenBack ? this.fallback.backend : this.primary.backend
  }

  private async run<T>(op: string, fn: (vault: CredentialVault) => Promise<T>): Promise<T> {
    if (this.fallenBack) return fn(this.fallback)
    try {
      return await fn(this.primary)
    } catch (err) {
      this.fallenBack = true
      this.log?.({
        kind: 'vault.keychain_fallback',
        op,
        error: err instanceof Error ? err.message : String(err),
      })
      return fn(this.fallback)
    }
  }

  get(integrationId: string): Promise<VaultTokenRecord | null> {
    return this.run('get', (v) => v.get(integrationId))
  }

  set(integrationId: string, record: VaultTokenRecord): Promise<void> {
    return this.run('set', (v) => v.set(integrationId, record))
  }

  delete(integrationId: string): Promise<boolean> {
    return this.run('delete', (v) => v.delete(integrationId))
  }

  has(integrationId: string): Promise<boolean> {
    return this.run('has', (v) => v.has(integrationId))
  }

  async summarize(integrationId: string, now = Date.now()): Promise<VaultCredentialSummary> {
    return summarizeVaultRecord(await this.get(integrationId), this.backend, now)
  }

  listIds(): Promise<string[]> {
    return this.run('listIds', (v) => v.listIds())
  }
}
