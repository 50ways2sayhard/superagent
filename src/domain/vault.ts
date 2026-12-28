// Source-neutral Hub Credential Vault contracts.
// Zero internal imports so every layer (domain, adapters, hub, api, server) can share them.

export type VaultBackendKind = 'keychain' | 'file' | 'memory'

export interface VaultTokenRecord {
  accessToken?: string
  refreshToken?: string
  tokenType?: string
  scope?: string
  expiresAt?: number
  accountId?: string
  accountLabel?: string
  extra?: Record<string, string>
  updatedAt: number
}

export interface VaultCredentialSummary {
  configured: boolean
  backend: VaultBackendKind
  expiresAt?: number
  expired?: boolean
  hasRefreshToken?: boolean
  accountId?: string
  accountLabel?: string
  scope?: string
  updatedAt?: number
}

export function summarizeVaultRecord(
  record: VaultTokenRecord | null,
  backend: VaultBackendKind,
  now = Date.now(),
): VaultCredentialSummary {
  if (!record) return { configured: false, backend }
  return {
    configured: true,
    backend,
    ...(record.expiresAt !== undefined
      ? { expiresAt: record.expiresAt, expired: record.expiresAt <= now }
      : {}),
    ...(record.refreshToken ? { hasRefreshToken: true } : {}),
    ...(record.accountId ? { accountId: record.accountId } : {}),
    ...(record.accountLabel ? { accountLabel: record.accountLabel } : {}),
    ...(record.scope ? { scope: record.scope } : {}),
    updatedAt: record.updatedAt,
  }
}

export interface CredentialVault {
  readonly backend: VaultBackendKind
  get(integrationId: string): Promise<VaultTokenRecord | null>
  set(integrationId: string, record: VaultTokenRecord): Promise<void>
  delete(integrationId: string): Promise<boolean>
  has(integrationId: string): Promise<boolean>
  summarize(integrationId: string, now?: number): Promise<VaultCredentialSummary>
  listIds(): Promise<string[]>
}
