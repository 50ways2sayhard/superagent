// In-memory CredentialVault for tests and `:memory:` hubs.
// Zero `hub` imports (ADR-0001).
import {
  summarizeVaultRecord,
  type CredentialVault,
  type VaultBackendKind,
  type VaultCredentialSummary,
  type VaultTokenRecord,
} from '../../domain/vault.ts'

const VAULT_ID_RE = /^[a-z0-9][a-z0-9._-]{0,47}$/

export function normalizeVaultIntegrationId(raw: string): string {
  const id = raw.trim().toLowerCase()
  if (!VAULT_ID_RE.test(id) || id.includes('..')) {
    throw new Error(`invalid vault integration id "${raw}"`)
  }
  return id
}

function cloneRecord(rec: VaultTokenRecord): VaultTokenRecord {
  return {
    ...rec,
    ...(rec.extra ? { extra: { ...rec.extra } } : {}),
  }
}

export class MemoryCredentialVault implements CredentialVault {
  readonly backend: VaultBackendKind = 'memory'
  private readonly records = new Map<string, VaultTokenRecord>()

  async get(integrationId: string): Promise<VaultTokenRecord | null> {
    const id = normalizeVaultIntegrationId(integrationId)
    const rec = this.records.get(id)
    return rec ? cloneRecord(rec) : null
  }

  async set(integrationId: string, record: VaultTokenRecord): Promise<void> {
    const id = normalizeVaultIntegrationId(integrationId)
    this.records.set(id, cloneRecord(record))
  }

  async delete(integrationId: string): Promise<boolean> {
    const id = normalizeVaultIntegrationId(integrationId)
    return this.records.delete(id)
  }

  async has(integrationId: string): Promise<boolean> {
    const id = normalizeVaultIntegrationId(integrationId)
    return this.records.has(id)
  }

  async summarize(integrationId: string, now = Date.now()): Promise<VaultCredentialSummary> {
    return summarizeVaultRecord(await this.get(integrationId), this.backend, now)
  }

  async listIds(): Promise<string[]> {
    return [...this.records.keys()].sort()
  }
}
