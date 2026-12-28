import type { Db } from '../store/db.ts'

export type UserScope = 'full' | 'readonly_debug'

export const USER_SCOPES: readonly UserScope[] = ['full', 'readonly_debug']

export interface User {
  login: string
  admin: boolean
  scope?: UserScope
}

function normalizeScope(raw: unknown): UserScope {
  return raw === 'readonly_debug' ? 'readonly_debug' : 'full'
}

export function userExists(db: Db, login: string): boolean {
  return !!db.prepare('SELECT 1 FROM user WHERE login = ?').get(login)
}

export function isUserAdmin(db: Db, login: string): boolean {
  const row = db.prepare('SELECT admin FROM user WHERE login = ?').get(login) as
    | { admin: number }
    | undefined
  return row?.admin === 1
}

export function upsertUserToken(
  db: Db,
  input: { login: string; tokenHash: string; admin: boolean; scope?: UserScope; createdAt: number },
): void {
  const scope: UserScope = input.scope === 'readonly_debug' ? 'readonly_debug' : 'full'
  const admin = scope === 'readonly_debug' ? 0 : input.admin ? 1 : 0
  db.prepare(
    `INSERT INTO user (login, token_hash, admin, scope, created_at) VALUES (?, ?, ?, ?, ?)
     ON CONFLICT (login) DO UPDATE SET token_hash = excluded.token_hash, admin = excluded.admin, scope = excluded.scope`,
  ).run(input.login, input.tokenHash, admin, scope, input.createdAt)
}

export function ensureAdminUserToken(
  db: Db,
  input: { login: string; tokenHash: string; createdAt: number },
): boolean {
  return (
    db
      .prepare(
        `INSERT INTO user (login, token_hash, admin, scope, created_at) VALUES (?, ?, 1, 'full', ?)
         ON CONFLICT (login) DO UPDATE SET token_hash = excluded.token_hash, admin = 1, scope = 'full'
         WHERE token_hash != excluded.token_hash OR admin != 1 OR scope != 'full'`,
      )
      .run(input.login, input.tokenHash, input.createdAt).changes > 0
  )
}

export function findUserByTokenHash(db: Db, tokenHash: string): User | null {
  const row = db
    .prepare('SELECT login, admin, scope FROM user WHERE token_hash = ?')
    .get(tokenHash) as { login: string; admin: number; scope?: string | null } | undefined
  if (!row) return null
  const scope = normalizeScope(row.scope)
  return {
    login: row.login,
    admin: scope === 'readonly_debug' ? false : row.admin === 1,
    scope,
  }
}

export function hasAnyAdminUser(db: Db): boolean {
  return !!db.prepare("SELECT 1 FROM user WHERE admin = 1 AND scope = 'full'").get()
}
