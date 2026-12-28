// Client users (§1 principle 2: identity is checked in code). Each login has one token, stored
// hashed; admins may manage Nodes and users. The only writer of `user`.
import { randomBytes } from 'node:crypto'
import { tokenHash as hash } from '../../protocol/auth.ts'
import { journal } from './journal.ts'
import {
  ensureAdminUserToken,
  findUserByTokenHash,
  hasAnyAdminUser,
  upsertUserToken,
  USER_SCOPES,
  userExists,
  type User,
  type UserScope,
} from '../repos/users.ts'
import type { Db } from './db.ts'

export { USER_SCOPES, type User, type UserScope }

export class Users {
  c: { db: Db; now: () => number; log?: (e: Record<string, unknown>) => void }
  constructor(c: Users['c']) {
    this.c = c
  }

  exists(login: string): boolean {
    return userExists(this.c.db, login)
  }

  // Creates the user, or issues a new token (the old one stops working). Returns the token once.
  add(login: string, opts: { admin?: boolean; scope?: UserScope } = {}): string {
    if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/.test(login)) throw new Error(`invalid login: ${login}`)
    const scope: UserScope = opts.scope ?? 'full'
    if (!USER_SCOPES.includes(scope)) throw new Error(`invalid scope: ${String(opts.scope)}`)
    if (scope === 'readonly_debug' && opts.admin) {
      throw new Error('readonly_debug user cannot also be admin')
    }
    const token = randomBytes(24).toString('base64url')
    upsertUserToken(this.c.db, {
      login,
      tokenHash: hash(token),
      admin: scope === 'readonly_debug' ? false : !!opts.admin,
      scope,
      createdAt: this.c.now(),
    })
    journal(
      this.c,
      'user.token_issued',
      {},
      { login, admin: scope === 'readonly_debug' ? false : !!opts.admin, scope },
    )
    return token
  }

  // `superagent init` wrote this admin's token hash into hub.yaml; make sure it is the one that works.
  ensureAdmin(login: string, tokenSha256: string) {
    const changed = ensureAdminUserToken(this.c.db, {
      login,
      tokenHash: tokenSha256,
      createdAt: this.c.now(),
    })
    if (changed)
      journal(
        this.c,
        'user.token_issued',
        {},
        { login, admin: true, scope: 'full', from: 'config' },
      )
  }

  authenticate(token: string | undefined): User | null {
    if (!token) return null
    return findUserByTokenHash(this.c.db, hash(token))
  }

  hasAdmin(): boolean {
    return hasAnyAdminUser(this.c.db)
  }
}
