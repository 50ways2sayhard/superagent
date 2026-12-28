// Host-enforced security guards for conversational control-plane tools (C1):
// Layer 1: source & direct-session isolation (blocks GitHub/Webhook/Cron/inferred/relay & replay)
// Layer 2: RBAC via Hub `user.admin` & per-ticket visibility
// Layer 3: file access whitelist & sensitive-path blacklist
import { realpath, stat } from 'node:fs/promises'
import { resolve } from 'node:path'
import { isPathInside, isSensitiveFilePath } from '../shared/path-guard.ts'
export { isPathInside, isSensitiveFilePath } from '../shared/path-guard.ts'
import { getTicketInitiator } from '../repos/tickets.ts'
import { getTriggerRecord } from '../repos/triggers.ts'
import { isUserAdmin } from '../repos/users.ts'
import type { Db } from '../store/db.ts'
export {
  checkDbAccessToolCall,
  DB_ACCESS_BLOCK_MESSAGE,
  isSuperAgentDbBashCommand,
  isSuperAgentDbFilePath,
} from '../../protocol/db-guard.ts'

export const DIRECT_CONTROL_SOURCES: ReadonlySet<string> = new Set(['gui', 'cli'])

export interface ControlCaller {
  triggerId: string
  source: string
  login: string
  admin: boolean
  threadId: string
  clientSessionId?: string
  handedBackFrom?: string
}

export interface ControlAuthError {
  ok: false
  status: 400 | 403
  code: 'MISSING_TRIGGER' | 'FORBIDDEN_SOURCE' | 'ADMIN_ONLY'
  error: string
}

export type ControlAuthResult = { ok: true; caller: ControlCaller } | ControlAuthError

export type FilePathCheckResult =
  | { ok: true; realPath: string; matchedRoot: string }
  | { ok: false; code: 'SENSITIVE_FILE' | 'OUTSIDE_WHITELIST' | 'NOT_FOUND'; error: string }

export function authorizeControlTrigger(
  db: Db,
  triggerId: string | undefined,
  opts?: { requireAdmin?: boolean; allowSettled?: boolean },
): ControlAuthResult {
  const tid = triggerId?.trim()
  if (!tid) {
    return {
      ok: false,
      status: 403,
      code: 'FORBIDDEN_SOURCE',
      error: 'control tools require an active direct human trigger context',
    }
  }

  const row = getTriggerRecord(db, tid)
  if (!row) {
    return {
      ok: false,
      status: 403,
      code: 'FORBIDDEN_SOURCE',
      error: 'control tools require a valid trigger context',
    }
  }
  if (opts?.allowSettled !== true && row.disposition !== 'queued') {
    return {
      ok: false,
      status: 403,
      code: 'FORBIDDEN_SOURCE',
      error: 'control tools are only allowed while the direct trigger is queued',
    }
  }

  const trigger = row.trigger
  if (!trigger) {
    return {
      ok: false,
      status: 403,
      code: 'FORBIDDEN_SOURCE',
      error: 'control tools could not verify trigger metadata',
    }
  }

  if (
    trigger.actor?.human !== true ||
    trigger.addressed !== 'direct' ||
    !DIRECT_CONTROL_SOURCES.has(trigger.source) ||
    Boolean(trigger.origin)
  ) {
    return {
      ok: false,
      status: 403,
      code: 'FORBIDDEN_SOURCE',
      error: 'control tools are restricted to direct human GUI/CLI sessions',
    }
  }

  const login = trigger.actor.login
  const admin = isUserAdmin(db, login)
  if (opts?.requireAdmin && !admin) {
    return {
      ok: false,
      status: 403,
      code: 'ADMIN_ONLY',
      error: 'admin privileges required for this operation',
    }
  }

  const rawSession = trigger.meta?.clientSessionId
  const clientSessionId =
    typeof rawSession === 'string' && rawSession.trim() ? rawSession.trim() : undefined
  const rawHandback = trigger.meta?.handbackFrom
  const handedBackFrom =
    typeof rawHandback === 'string' && rawHandback.trim() ? rawHandback.trim() : undefined

  return {
    ok: true,
    caller: {
      triggerId: tid,
      source: trigger.source,
      login,
      admin,
      threadId: trigger.threadId,
      ...(clientSessionId ? { clientSessionId } : {}),
      ...(handedBackFrom ? { handedBackFrom } : {}),
    },
  }
}

export function ticketInitiator(db: Db, ticketId: string): string | undefined {
  return getTicketInitiator(db, ticketId)
}

export function canAccessTicket(
  db: Db,
  ticketId: string,
  caller: Pick<ControlCaller, 'login' | 'admin'>,
): boolean {
  if (caller.admin) return true
  const login = caller.login.trim()
  const initiator = ticketInitiator(db, ticketId)?.trim()
  return Boolean(login && initiator && initiator === login)
}

export async function checkAllowedFilePath(
  targetPath: string,
  allowedRoots: string[],
): Promise<FilePathCheckResult> {
  const trimmedTarget = targetPath.trim()
  if (!trimmedTarget) {
    return { ok: false, code: 'NOT_FOUND', error: 'path is required' }
  }
  const isDirHint = /[\\/]$/.test(trimmedTarget)
  const resolvedTarget = resolve(trimmedTarget)
  const resolvedRoots: { raw: string; real: string }[] = []
  for (const root of allowedRoots) {
    if (!root?.trim()) continue
    const rawRoot = resolve(root)
    try {
      resolvedRoots.push({ raw: rawRoot, real: await realpath(rawRoot) })
    } catch {
      // Skip non-existent or inaccessible root directories.
    }
  }

  let rawBase: string | undefined
  for (const r of resolvedRoots) {
    const base = isPathInside(resolvedTarget, r.real)
      ? r.real
      : isPathInside(resolvedTarget, r.raw)
        ? r.raw
        : undefined
    if (base && (!rawBase || base.length > rawBase.length)) {
      rawBase = base
    }
  }
  const rawCheckTarget = isDirHint ? `${resolvedTarget}/` : resolvedTarget
  if (isSensitiveFilePath(rawCheckTarget, rawBase)) {
    return {
      ok: false,
      code: 'SENSITIVE_FILE',
      error: 'access to sensitive or credential files is blocked',
    }
  }

  let realTarget: string
  let isDir: boolean
  try {
    realTarget = await realpath(resolvedTarget)
    isDir = (await stat(realTarget)).isDirectory()
  } catch (err) {
    const code = (err as { code?: string } | null)?.code
    if (code === 'ENOENT' || code === 'ENOTDIR') {
      return { ok: false, code: 'NOT_FOUND', error: 'file not found' }
    }
    return { ok: false, code: 'OUTSIDE_WHITELIST', error: 'unable to resolve file path' }
  }

  let matched: { raw: string; real: string } | undefined
  for (const r of resolvedRoots) {
    if (isPathInside(realTarget, r.real) && (!matched || r.real.length > matched.real.length)) {
      matched = r
    }
  }

  // Re-check after symlink resolution so a symlink named `readme.txt -> .env` or
  // a sensitive directory with a source extension (e.g. `credentials.ts/`) cannot bypass.
  const realCheckTarget = isDir ? `${realTarget}/` : realTarget
  if (isSensitiveFilePath(realCheckTarget, matched?.real)) {
    return {
      ok: false,
      code: 'SENSITIVE_FILE',
      error: 'access to sensitive or credential files is blocked',
    }
  }

  if (matched) {
    return { ok: true, realPath: realTarget, matchedRoot: matched.real }
  }

  return {
    ok: false,
    code: 'OUTSIDE_WHITELIST',
    error: 'path is outside allowed workspace roots',
  }
}
