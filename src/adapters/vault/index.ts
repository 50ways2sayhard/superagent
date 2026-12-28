// Factory and re-exports for Hub Credential Vault adapters (`src/adapters/vault/`).
// Zero `hub` imports (ADR-0001).
import type { CredentialVault } from '../../domain/vault.ts'
import { EncryptedFileVault, type EncryptedFileVaultOptions } from './file-vault.ts'
import {
  FallbackCredentialVault,
  MacKeychainVault,
  defaultSecurityExec,
  type MacKeychainVaultOptions,
  type SecurityExecFn,
} from './keychain-vault.ts'
import { MemoryCredentialVault, normalizeVaultIntegrationId } from './memory-vault.ts'

export {
  EncryptedFileVault,
  FallbackCredentialVault,
  MacKeychainVault,
  MemoryCredentialVault,
  defaultSecurityExec,
  normalizeVaultIntegrationId,
}
export type { EncryptedFileVaultOptions, MacKeychainVaultOptions, SecurityExecFn }

export type VaultFactoryMode = 'auto' | 'keychain' | 'file' | 'memory'

export interface CreateCredentialVaultOptions {
  vaultDir?: string
  mode?: VaultFactoryMode
  platform?: NodeJS.Platform
  execSecurity?: SecurityExecFn
  log?: (entry: Record<string, unknown>) => void
}

function parseEnvBackend(raw: string | undefined): VaultFactoryMode | undefined {
  const s = raw?.trim().toLowerCase()
  if (s === 'auto' || s === 'keychain' || s === 'file' || s === 'memory') return s
  return undefined
}

export function createCredentialVault(opts: CreateCredentialVaultOptions = {}): CredentialVault {
  const platform = opts.platform ?? process.platform
  const mode: VaultFactoryMode =
    opts.mode ??
    parseEnvBackend(process.env.SA_VAULT_BACKEND) ??
    (process.env.NODE_TEST_CONTEXT ? 'file' : 'auto')

  if (!opts.vaultDir || mode === 'memory') {
    return new MemoryCredentialVault()
  }
  if (mode === 'file') {
    return new EncryptedFileVault({ vaultDir: opts.vaultDir })
  }
  if (mode === 'keychain') {
    return new MacKeychainVault({ vaultDir: opts.vaultDir, execSecurity: opts.execSecurity })
  }
  if (platform === 'darwin') {
    return new FallbackCredentialVault(
      new MacKeychainVault({ vaultDir: opts.vaultDir, execSecurity: opts.execSecurity }),
      new EncryptedFileVault({ vaultDir: opts.vaultDir }),
      opts.log,
    )
  }
  return new EncryptedFileVault({ vaultDir: opts.vaultDir })
}
