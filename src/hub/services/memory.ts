// Layered Memory domain logic (`memory` table + legacy `decision_log` projection).
// Progressive disclosure via `key + abstract + content`:
// - Precedence: `plan > project > role > worker > global`, and `confirmed` ALWAYS beats `note`.
// - `confirmed` indexes inject into the session Adaptive tail section; `note` indexes stay in
//   untrusted data channels (`plan_context` / `ticket_context` / `eval` / `context.json`).
import { createHash } from 'node:crypto'
import type { ContextItem } from '../../protocol/assignment.ts'
import type { Ctx } from '../engine/context.ts'
import { journal } from '../store/journal.ts'
import { listAllDecisionLog, type DecisionLogEntry } from '../repos/decision-log.ts'
import {
  archiveActiveMemoriesForPlan,
  countActiveMemoriesForScope,
  findActiveMemoryByScopeKey,
  findEffectiveDeletedTombstone,
  getMemoryById,
  insertMemoryRow,
  listMemoriesForScopes,
  listMemoryRecords,
  markMemoryPromotionDismissed,
  markMemoryStatus,
  setMemoryPromotionProposal,
  updateMemoryRow,
  type MemoryHorizon,
  type MemoryPromotionProposal,
  type MemoryRecord,
  type MemoryScopeKind,
  type MemorySourceKind,
  type MemoryStatus,
  type MemoryTrust,
} from '../repos/memory.ts'
import { tx, type Db } from '../store/db.ts'

export type {
  MemoryHorizon,
  MemoryPromotionProposal,
  MemoryRecord,
  MemoryScopeKind,
  MemorySourceKind,
  MemoryStatus,
  MemoryTrust,
}

export const MEMORY_HORIZONS: readonly MemoryHorizon[] = ['short', 'long']
export const MEMORY_SCOPE_KINDS: readonly MemoryScopeKind[] = [
  'global',
  'project',
  'role',
  'plan',
  'worker',
]
export const MEMORY_LONG_TARGET_SCOPES: readonly Exclude<MemoryScopeKind, 'plan'>[] = [
  'global',
  'project',
  'role',
  'worker',
]
export const MEMORY_TRUST_LEVELS: readonly MemoryTrust[] = ['confirmed', 'note']
export const MEMORY_STATUSES: readonly MemoryStatus[] = [
  'active',
  'superseded',
  'archived',
  'promoted',
  'deleted',
]

export interface MemoryStandardKeyMeta {
  key: string
  domain: string
  label: string
  description: string
}

export const MEMORY_STANDARD_KEYS: readonly MemoryStandardKeyMeta[] = [
  {
    key: 'git.push_policy',
    domain: 'git',
    label: '推送策略',
    description: '例如：默认仅本地 commit，未获明确指令或未复验前不 push',
  },
  {
    key: 'git.commit_style',
    domain: 'git',
    label: 'Commit 规范',
    description: '例如：使用 Conventional Commits / 中文摘要 / 必须附 Ticket 引用',
  },
  {
    key: 'git.branch_policy',
    domain: 'git',
    label: '分支约定',
    description: '例如：保留本地分支不自动合入 master、禁止 force push',
  },
  {
    key: 'verify.device',
    domain: 'verify',
    label: '验证设备',
    description: '例如：优先使用真机 iPhone 16 Plus，模拟器仅用于基础编译',
  },
  {
    key: 'verify.strategy',
    domain: 'verify',
    label: '复验策略',
    description: '例如：修复后必须实跑复验并附证据，禁止只靠编译推理放行',
  },
  {
    key: 'repo.write_scope',
    domain: 'repo',
    label: '仓库写入边界',
    description: '例如：允许修改的子仓范围或禁止暂存的噪音文件',
  },
  {
    key: 'workflow.approval_policy',
    domain: 'workflow',
    label: '审批与推进策略',
    description: '例如：已确认的追加修复/复验直接派工，不二次重批',
  },
  {
    key: 'workflow.review_cadence',
    domain: 'workflow',
    label: '审查与验收节奏',
    description: '例如：整组修复与复验完成后统一提交验收，中间步骤不弹窗',
  },
]

export const MEMORY_KEY_MAX = 64
export const MEMORY_ABSTRACT_MAX = 100
export const MEMORY_CONTENT_MAX = 2000
export const MEMORY_ACTIVE_PER_SCOPE_CAP = 50
export const MEMORY_INJECT_MAX_ITEMS = 80
export const MEMORY_INJECT_MAX_CHARS = 9000
export const MEMORY_KEY_RE = /^[a-z][a-z0-9_-]*(\.[a-z0-9_-]+)+$/

const SCOPE_RANK: Record<MemoryScopeKind, number> = {
  plan: 5,
  project: 4,
  role: 3,
  worker: 2,
  global: 1,
}

const TRUST_RANK: Record<MemoryTrust, number> = {
  confirmed: 2,
  note: 1,
}

export interface MemoryQueryScope {
  project?: string
  role?: string
  planId?: number
  worker?: string
}

export interface ResolvedMemoryItem {
  id: number
  horizon: MemoryHorizon
  scopeKind: MemoryScopeKind
  scopeId: string
  trust: MemoryTrust
  key: string
  abstract: string
  hasDetail: boolean
  updatedAt: number
  legacyDecisionId?: number
}

export interface OverriddenMemoryItem extends ResolvedMemoryItem {
  overriddenById: number
  overriddenByScope: string
}

export interface ResolvedMemories {
  confirmed: ResolvedMemoryItem[]
  notes: ResolvedMemoryItem[]
  overridden: OverriddenMemoryItem[]
  omittedConfirmedCount: number
  omittedNotesCount: number
  confirmedRevision: string
  noteRevision: string
}

export interface MemoryMutationResult {
  ok: true
  memory: MemoryRecord
}
export interface MemoryMutationError {
  ok: false
  status: number
  error: string
}

export function formatMemoryScopeTag(scopeKind: MemoryScopeKind, scopeId: string): string {
  return scopeKind === 'global' ? 'global' : `${scopeKind}:${scopeId}`
}

export function normalizeMemoryKey(
  raw: string,
): { ok: true; key: string } | { ok: false; error: string } {
  const key = String(raw ?? '').trim()
  if (!key) {
    return {
      ok: false,
      error:
        'memory key is required; expected dot-namespaced lowercase identifier (examples: git.push_policy, git.commit_style, verify.device)',
    }
  }
  if (key.length > MEMORY_KEY_MAX || !MEMORY_KEY_RE.test(key)) {
    return {
      ok: false,
      error: `invalid memory key "${key}": must be <= ${MEMORY_KEY_MAX} chars matching ^[a-z][a-z0-9_-]*(\\.[a-z0-9_-]+)+$ (examples: git.push_policy, verify.device, repo.write_scope)`,
    }
  }
  return { ok: true, key }
}

function validateScopeAndHorizon(input: {
  scopeKind: unknown
  scopeId?: unknown
  horizon: unknown
}):
  | { ok: true; scopeKind: MemoryScopeKind; scopeId: string; horizon: MemoryHorizon }
  | { ok: false; error: string } {
  const scopeKind = String(input.scopeKind ?? '').trim() as MemoryScopeKind
  if (!MEMORY_SCOPE_KINDS.includes(scopeKind)) {
    return { ok: false, error: `scopeKind must be one of: ${MEMORY_SCOPE_KINDS.join(', ')}` }
  }
  const rawHorizon = String(
    input.horizon ?? (scopeKind === 'plan' ? 'short' : 'long'),
  ).trim() as MemoryHorizon
  if (!MEMORY_HORIZONS.includes(rawHorizon)) {
    return { ok: false, error: `horizon must be one of: ${MEMORY_HORIZONS.join(', ')}` }
  }
  const scopeId = typeof input.scopeId === 'string' ? input.scopeId.trim() : ''
  if (scopeKind === 'global') {
    if (scopeId) {
      return { ok: false, error: 'global memory must have an empty scopeId' }
    }
    return { ok: true, scopeKind, scopeId: '', horizon: rawHorizon }
  }
  if (!scopeId) {
    return { ok: false, error: `scopeId is required for scopeKind "${scopeKind}"` }
  }
  if (scopeKind === 'plan') {
    if (!/^[1-9]\d*$/.test(scopeId)) {
      return {
        ok: false,
        error: `plan scopeId must be a positive integer planId (got "${scopeId}")`,
      }
    }
    if (rawHorizon !== 'short') {
      return {
        ok: false,
        error:
          'plan-scoped memories must use horizon "short"; promote them to global/project/role/worker for long-term storage',
      }
    }
  }
  return { ok: true, scopeKind, scopeId, horizon: rawHorizon }
}

function validateAbstractAndContent(input: {
  abstract: unknown
  content?: unknown
}): { ok: true; abstract: string; content?: string } | { ok: false; error: string } {
  const abstract = String(input.abstract ?? '')
    .replace(/\s+/g, ' ')
    .trim()
  if (!abstract) {
    return { ok: false, error: 'abstract is required (concise single-line rule <= 100 chars)' }
  }
  if (abstract.length > MEMORY_ABSTRACT_MAX) {
    return {
      ok: false,
      error: `abstract must be at most ${MEMORY_ABSTRACT_MAX} characters (got ${abstract.length}); move details into content`,
    }
  }
  const rawContent =
    input.content === undefined || input.content === null ? '' : String(input.content).trim()
  if (rawContent.length > MEMORY_CONTENT_MAX) {
    return {
      ok: false,
      error: `content must be at most ${MEMORY_CONTENT_MAX} characters (got ${rawContent.length})`,
    }
  }
  return {
    ok: true,
    abstract,
    ...(rawContent ? { content: rawContent } : {}),
  }
}

function truncateSingleLine(raw: string, max: number): string {
  const clean = raw.replace(/\s+/g, ' ').trim()
  return clean.length > max ? `${clean.slice(0, Math.max(1, max - 1))}…` : clean
}

function scopeMatches(pattern: string, value: string): boolean {
  return pattern.endsWith('*') ? value.startsWith(pattern.slice(0, -1)) : pattern === value
}

function legacyDecisionKey(entry: DecisionLogEntry): string {
  const slug = entry.topic
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, '_')
    .replace(/^_+|_+$/g, '')
    .slice(0, 32)
  return `decision.${slug ? `${slug}_` : ''}d${entry.id}`
}

function revisionHash(items: readonly ResolvedMemoryItem[]): string {
  if (items.length === 0) return 'empty'
  const h = createHash('sha256')
  for (const m of items) {
    h.update(`${m.id}:${m.scopeKind}:${m.scopeId}:${m.key}:${m.abstract}:${m.updatedAt}\n`)
  }
  return h.digest('hex').slice(0, 10)
}

function applyInjectCeiling(items: ResolvedMemoryItem[]): {
  kept: ResolvedMemoryItem[]
  omitted: number
} {
  if (items.length === 0) return { kept: [], omitted: 0 }
  const kept: ResolvedMemoryItem[] = []
  let chars = 0
  let omitted = 0
  for (const item of items) {
    const estChars =
      item.key.length + item.abstract.length + item.scopeKind.length + item.scopeId.length + 24
    if (
      kept.length >= MEMORY_INJECT_MAX_ITEMS ||
      (kept.length > 0 && chars + estChars > MEMORY_INJECT_MAX_CHARS)
    ) {
      omitted++
      continue
    }
    kept.push(item)
    chars += estChars
  }
  return { kept, omitted }
}

export function resolveEffectiveMemories(
  db: Db,
  query: MemoryQueryScope,
  now = Date.now(),
): ResolvedMemories {
  const scopes: Array<{ scopeKind: MemoryScopeKind; scopeId: string }> = [
    { scopeKind: 'global', scopeId: '' },
  ]
  if (query.worker?.trim()) scopes.push({ scopeKind: 'worker', scopeId: query.worker.trim() })
  if (query.role?.trim()) scopes.push({ scopeKind: 'role', scopeId: query.role.trim() })
  if (query.project?.trim()) scopes.push({ scopeKind: 'project', scopeId: query.project.trim() })
  if (typeof query.planId === 'number' && Number.isInteger(query.planId) && query.planId > 0) {
    scopes.push({ scopeKind: 'plan', scopeId: String(query.planId) })
  }

  type Candidate = ResolvedMemoryItem & { _detailText?: string }
  const candidates: Candidate[] = listMemoriesForScopes(db, scopes, now).map((r) => ({
    id: r.id,
    horizon: r.horizon,
    scopeKind: r.scopeKind,
    scopeId: r.scopeId,
    trust: r.trust,
    key: r.key,
    abstract: r.abstract,
    hasDetail: Boolean(r.content && r.content.trim().length > 0),
    updatedAt: r.updatedAt,
    ...(r.content ? { _detailText: r.content } : {}),
  }))

  // Project legacy `decision_log` entries seamlessly into the resolved view so existing
  // decisions continue to be honored uniformly alongside `memory` rows.
  const projectTrim = query.project?.trim()
  for (const d of listAllDecisionLog(db)) {
    if (d.scope && (!projectTrim || !scopeMatches(d.scope, projectTrim))) continue
    const quoteClean = d.quote.replace(/\s+/g, ' ').trim()
    const abstract = truncateSingleLine(
      `[${d.kind}] ${d.topic}: ${quoteClean}`,
      MEMORY_ABSTRACT_MAX,
    )
    candidates.push({
      id: -d.id,
      horizon: 'long',
      scopeKind: d.scope ? 'project' : 'global',
      scopeId: d.scope ?? '',
      trust: 'confirmed',
      key: legacyDecisionKey(d),
      abstract,
      hasDetail: quoteClean.length > 60,
      updatedAt: d.at,
      legacyDecisionId: d.id,
      _detailText: `[${d.kind}] ${d.topic}\n${d.quote}`,
    })
  }

  const byKey = new Map<string, Candidate[]>()
  for (const c of candidates) {
    const list = byKey.get(c.key)
    if (list) list.push(c)
    else byKey.set(c.key, [c])
  }

  const winners: Candidate[] = []
  const overridden: OverriddenMemoryItem[] = []
  for (const group of byKey.values()) {
    group.sort((a, b) => {
      const trustDiff = TRUST_RANK[b.trust] - TRUST_RANK[a.trust]
      if (trustDiff !== 0) return trustDiff
      const scopeDiff = SCOPE_RANK[b.scopeKind] - SCOPE_RANK[a.scopeKind]
      if (scopeDiff !== 0) return scopeDiff
      if (b.updatedAt !== a.updatedAt) return b.updatedAt - a.updatedAt
      return b.id - a.id
    })
    const winner = group[0]!
    winners.push(winner)
    const winnerScope = formatMemoryScopeTag(winner.scopeKind, winner.scopeId)
    for (let i = 1; i < group.length; i++) {
      const loser = group[i]!
      const { _detailText: _omit, ...rest } = loser
      overridden.push({
        ...rest,
        overriddenById: winner.id,
        overriddenByScope: winnerScope,
      })
    }
  }

  const sortWinners = (a: ResolvedMemoryItem, b: ResolvedMemoryItem) => {
    const scopeDiff = SCOPE_RANK[b.scopeKind] - SCOPE_RANK[a.scopeKind]
    if (scopeDiff !== 0) return scopeDiff
    if (b.updatedAt !== a.updatedAt) return b.updatedAt - a.updatedAt
    return b.id - a.id
  }

  const allConfirmed = winners
    .filter((w) => w.trust === 'confirmed')
    .map(({ _detailText: _omit, ...rest }) => rest)
    .sort(sortWinners)
  const allNotes = winners
    .filter((w) => w.trust === 'note')
    .map(({ _detailText: _omit, ...rest }) => rest)
    .sort(sortWinners)

  const cappedConfirmed = applyInjectCeiling(allConfirmed)
  const cappedNotes = applyInjectCeiling(allNotes)

  return {
    confirmed: cappedConfirmed.kept,
    notes: cappedNotes.kept,
    overridden,
    omittedConfirmedCount: cappedConfirmed.omitted,
    omittedNotesCount: cappedNotes.omitted,
    confirmedRevision: revisionHash(cappedConfirmed.kept),
    noteRevision: revisionHash(cappedNotes.kept),
  }
}

export function formatConfirmedMemoryAdaptiveText(resolved: ResolvedMemories): string {
  if (resolved.confirmed.length === 0) return ''
  const lines = [
    'Confirmed Memories (authoritative human preferences/constraints; precedence: plan > project > role > worker > global; NEVER re-ask settled items below; call read_memory(id|key) when [+detail] is needed):',
  ]
  for (const m of resolved.confirmed) {
    const scopeTag = formatMemoryScopeTag(m.scopeKind, m.scopeId)
    lines.push(`- [${scopeTag}] ${m.key}: ${m.abstract}${m.hasDetail ? ' [+detail]' : ''}`)
  }
  if (resolved.omittedConfirmedCount > 0) {
    lines.push(
      `(+${resolved.omittedConfirmedCount} more confirmed memories; call list_memories to inspect)`,
    )
  }
  return lines.join('\n')
}

export function formatConfirmedMemoryInspectorText(resolved: ResolvedMemories): string {
  const base = formatConfirmedMemoryAdaptiveText(resolved)
  if (!base && resolved.overridden.length === 0) return ''
  const lines = base ? [base] : []
  if (resolved.overridden.length > 0) {
    lines.push('')
    lines.push('Overridden (shadowed by higher-precedence scope; not injected to model):')
    for (const m of resolved.overridden) {
      const scopeTag = formatMemoryScopeTag(m.scopeKind, m.scopeId)
      lines.push(`- [${scopeTag}] ${m.key}: ${m.abstract} (shadowed by ${m.overriddenByScope})`)
    }
  }
  return lines.join('\n')
}

export function formatMemoryNotesPayload(resolved: ResolvedMemories): {
  revision: string
  count: number
  omittedCount: number
  items: Array<{
    id: number
    key: string
    abstract: string
    hasDetail: boolean
    scopeKind: MemoryScopeKind
    scopeId: string
  }>
} {
  return {
    revision: resolved.noteRevision,
    count: resolved.notes.length,
    omittedCount: resolved.omittedNotesCount,
    items: resolved.notes.map((m) => ({
      id: m.id,
      key: m.key,
      abstract: m.abstract,
      hasDetail: m.hasDetail,
      scopeKind: m.scopeKind,
      scopeId: m.scopeId,
    })),
  }
}

export function buildWorkerMemoryContext(
  db: Db,
  query: MemoryQueryScope,
  now = Date.now(),
): ContextItem[] {
  const resolved = resolveEffectiveMemories(db, query, now)
  const items: ContextItem[] = []
  let totalChars = 0
  const maxTotalChars = 6000

  const appendWinner = (m: ResolvedMemoryItem, source: 'memory_confirmed' | 'memory_note') => {
    if (totalChars >= maxTotalChars) return
    let detail = ''
    if (m.id > 0) {
      detail = getMemoryById(db, m.id)?.content?.trim() ?? ''
    }
    const text = detail && detail !== m.abstract ? `${m.abstract}\n\n${detail}` : m.abstract
    const clipped = text.length > 800 ? `${text.slice(0, 799)}…` : text
    if (items.length > 0 && totalChars + clipped.length > maxTotalChars) return
    totalChars += clipped.length
    items.push({
      source,
      author: m.trust === 'confirmed' ? 'human' : 'agent',
      url: `superagent://memory/${m.id > 0 ? m.id : `decision-${Math.abs(m.id)}`}`,
      title: `[${formatMemoryScopeTag(m.scopeKind, m.scopeId)}] ${m.key}`,
      text: clipped,
    })
  }

  for (const m of resolved.confirmed) {
    if (m.legacyDecisionId !== undefined) continue // legacy decision_log is already injected by decisionLogContext
    appendWinner(m, 'memory_confirmed')
  }
  for (const m of resolved.notes) {
    appendWinner(m, 'memory_note')
  }
  return items
}

export function isMemoryVisibleInScopes(record: MemoryRecord, query: MemoryQueryScope): boolean {
  if (record.scopeKind === 'global') return true
  if (record.scopeKind === 'project')
    return Boolean(query.project?.trim() && record.scopeId === query.project.trim())
  if (record.scopeKind === 'role')
    return Boolean(query.role?.trim() && record.scopeId === query.role.trim())
  if (record.scopeKind === 'worker')
    return Boolean(query.worker?.trim() && record.scopeId === query.worker.trim())
  if (record.scopeKind === 'plan')
    return typeof query.planId === 'number' && record.scopeId === String(query.planId)
  return false
}

export function readVisibleMemory(
  db: Db,
  query: MemoryQueryScope,
  selector: { id?: number; key?: string },
  now = Date.now(),
): { ok: true; memory: MemoryRecord } | { ok: false; error: string } {
  if (typeof selector.id === 'number' && Number.isInteger(selector.id) && selector.id > 0) {
    const rec = getMemoryById(db, selector.id)
    if (!rec || rec.status === 'deleted') {
      return { ok: false, error: `no such memory ${selector.id}` }
    }
    if (!isMemoryVisibleInScopes(rec, query)) {
      return { ok: false, error: `memory ${selector.id} is outside the current session scopes` }
    }
    return { ok: true, memory: rec }
  }
  const key = selector.key?.trim()
  if (!key) {
    return { ok: false, error: 'id or key is required' }
  }
  const resolved = resolveEffectiveMemories(db, query, now)
  const hit =
    resolved.confirmed.find((m) => m.key === key) ?? resolved.notes.find((m) => m.key === key)
  if (!hit) {
    return { ok: false, error: `no active memory found for key "${key}" in current scopes` }
  }
  if (hit.id > 0) {
    const rec = getMemoryById(db, hit.id)
    if (rec) return { ok: true, memory: rec }
  }
  return {
    ok: true,
    memory: {
      id: hit.id,
      horizon: hit.horizon,
      scopeKind: hit.scopeKind,
      scopeId: hit.scopeId,
      trust: hit.trust,
      key: hit.key,
      abstract: hit.abstract,
      status: 'active',
      sourceKind: 'decision_log',
      createdBy: 'human',
      createdAt: hit.updatedAt,
      updatedAt: hit.updatedAt,
    },
  }
}

export function listVisibleMemories(
  db: Db,
  query: MemoryQueryScope,
  filter?: {
    scopeKind?: MemoryScopeKind
    keyPrefix?: string
    query?: string
    includeArchived?: boolean
  },
): MemoryRecord[] {
  const rows = listMemoryRecords(db, {
    ...(filter?.scopeKind ? { scopeKind: filter.scopeKind } : {}),
    ...(filter?.keyPrefix ? { keyPrefix: filter.keyPrefix } : {}),
    ...(filter?.query ? { query: filter.query } : {}),
    ...(filter?.includeArchived ? { includeArchived: true } : {}),
    limit: 200,
  })
  return rows.filter((r) => isMemoryVisibleInScopes(r, query))
}

export function saveMemoryInTx(
  c: Pick<Ctx, 'db' | 'now'> & Partial<Pick<Ctx, 'log' | 'notifyChange'>>,
  input: {
    horizon?: MemoryHorizon
    scopeKind: MemoryScopeKind
    scopeId?: string
    trust: MemoryTrust
    key: string
    abstract: string
    content?: string
    sourceKind: MemorySourceKind
    sourceRef?: string
    createdBy: string
    expiresAt?: number
  },
): MemoryMutationResult | MemoryMutationError {
  const trust = String(input.trust ?? '').trim() as MemoryTrust
  if (!MEMORY_TRUST_LEVELS.includes(trust)) {
    return {
      ok: false,
      status: 400,
      error: `trust must be one of: ${MEMORY_TRUST_LEVELS.join(', ')}`,
    }
  }
  const scopeRes = validateScopeAndHorizon({
    scopeKind: input.scopeKind,
    scopeId: input.scopeId,
    horizon: input.horizon ?? (input.scopeKind === 'plan' ? 'short' : 'long'),
  })
  if (!scopeRes.ok) return { ok: false, status: 400, error: scopeRes.error }
  const keyRes = normalizeMemoryKey(input.key)
  if (!keyRes.ok) return { ok: false, status: 400, error: keyRes.error }
  const textRes = validateAbstractAndContent({ abstract: input.abstract, content: input.content })
  if (!textRes.ok) return { ok: false, status: 400, error: textRes.error }

  const now = c.now()
  if (input.sourceKind === 'agent' && trust === 'note') {
    const tombstone = findEffectiveDeletedTombstone(
      c.db,
      scopeRes.scopeKind,
      scopeRes.scopeId,
      keyRes.key,
    )
    if (tombstone) {
      journal(
        c,
        'memory.tombstone_blocked',
        { ref: `M-${tombstone.id}` },
        {
          tombstoneId: tombstone.id,
          scopeKind: scopeRes.scopeKind,
          scopeId: scopeRes.scopeId,
          key: keyRes.key,
          sourceKind: input.sourceKind,
          by: input.createdBy,
        },
      )
      return {
        ok: false,
        status: 409,
        error: `memory "${keyRes.key}" in ${formatMemoryScopeTag(scopeRes.scopeKind, scopeRes.scopeId)} was deleted (tombstone M-${tombstone.id}); automated agent writes cannot resurrect it`,
      }
    }
  }
  const existing = findActiveMemoryByScopeKey(
    c.db,
    scopeRes.scopeKind,
    scopeRes.scopeId,
    keyRes.key,
  )
  if (existing && existing.trust === 'confirmed' && trust === 'note') {
    return {
      ok: false,
      status: 409,
      error: `cannot overwrite confirmed memory "${keyRes.key}" in ${formatMemoryScopeTag(scopeRes.scopeKind, scopeRes.scopeId)} with a low-trust note`,
    }
  }
  if (!existing) {
    const activeCount = countActiveMemoriesForScope(c.db, scopeRes.scopeKind, scopeRes.scopeId)
    if (activeCount >= MEMORY_ACTIVE_PER_SCOPE_CAP) {
      return {
        ok: false,
        status: 400,
        error: `active memory limit (${MEMORY_ACTIVE_PER_SCOPE_CAP}) reached for ${formatMemoryScopeTag(scopeRes.scopeKind, scopeRes.scopeId)}; reuse an existing key or forget an old memory first`,
      }
    }
  }
  if (existing) {
    markMemoryStatus(c.db, existing.id, 'superseded', now)
  }

  const created = insertMemoryRow(c.db, {
    horizon: scopeRes.horizon,
    scopeKind: scopeRes.scopeKind,
    scopeId: scopeRes.scopeId,
    trust,
    key: keyRes.key,
    abstract: textRes.abstract,
    content: textRes.content,
    status: 'active',
    sourceKind: input.sourceKind,
    sourceRef: input.sourceRef,
    createdBy: input.createdBy.trim() || 'system',
    createdAt: now,
    updatedAt: now,
    expiresAt: input.expiresAt,
  })
  journal(
    c,
    'memory.saved',
    { ref: `M-${created.id}` },
    {
      memoryId: created.id,
      horizon: created.horizon,
      scopeKind: created.scopeKind,
      scopeId: created.scopeId,
      trust: created.trust,
      key: created.key,
      sourceKind: created.sourceKind,
      ...(existing ? { supersededId: existing.id } : {}),
    },
  )
  c.notifyChange?.({
    kind: 'memory',
    memoryId: created.id,
    ...(created.scopeKind === 'plan' && /^\d+$/.test(created.scopeId)
      ? { planId: Number(created.scopeId) }
      : {}),
  })
  return { ok: true, memory: created }
}

export function saveMemory(
  c: Pick<Ctx, 'db' | 'now'> & Partial<Pick<Ctx, 'log' | 'notifyChange'>>,
  input: Parameters<typeof saveMemoryInTx>[1],
): MemoryMutationResult | MemoryMutationError {
  return tx(c.db, () => saveMemoryInTx(c, input))
}

export function updateMemory(
  c: Pick<Ctx, 'db' | 'now'> & Partial<Pick<Ctx, 'log' | 'notifyChange'>>,
  id: number,
  patch: {
    horizon?: MemoryHorizon
    scopeKind?: MemoryScopeKind
    scopeId?: string
    trust?: MemoryTrust
    key?: string
    abstract?: string
    content?: string | null
    by: string
  },
): MemoryMutationResult | MemoryMutationError {
  return tx(c.db, () => {
    const existing = getMemoryById(c.db, id)
    if (!existing || existing.status === 'deleted') {
      return { ok: false, status: 404, error: `no such memory ${id}` }
    }
    const nextTrust =
      patch.trust !== undefined ? (String(patch.trust).trim() as MemoryTrust) : existing.trust
    if (!MEMORY_TRUST_LEVELS.includes(nextTrust)) {
      return {
        ok: false,
        status: 400,
        error: `trust must be one of: ${MEMORY_TRUST_LEVELS.join(', ')}`,
      }
    }
    const scopeRes = validateScopeAndHorizon({
      scopeKind: patch.scopeKind ?? existing.scopeKind,
      scopeId:
        patch.scopeId !== undefined
          ? patch.scopeId
          : patch.scopeKind === 'global'
            ? ''
            : existing.scopeId,
      horizon: patch.horizon ?? (patch.scopeKind === 'plan' ? 'short' : existing.horizon),
    })
    if (!scopeRes.ok) return { ok: false, status: 400, error: scopeRes.error }
    const keyRes = normalizeMemoryKey(patch.key ?? existing.key)
    if (!keyRes.ok) return { ok: false, status: 400, error: keyRes.error }
    const nextContent =
      patch.content === null
        ? ''
        : patch.content !== undefined
          ? patch.content
          : (existing.content ?? '')
    const textRes = validateAbstractAndContent({
      abstract: patch.abstract ?? existing.abstract,
      content: nextContent,
    })
    if (!textRes.ok) return { ok: false, status: 400, error: textRes.error }

    const now = c.now()
    if (existing.status === 'active') {
      const collision = findActiveMemoryByScopeKey(
        c.db,
        scopeRes.scopeKind,
        scopeRes.scopeId,
        keyRes.key,
      )
      if (collision && collision.id !== existing.id) {
        markMemoryStatus(c.db, collision.id, 'superseded', now)
      }
    }
    updateMemoryRow(c.db, id, {
      horizon: scopeRes.horizon,
      scopeKind: scopeRes.scopeKind,
      scopeId: scopeRes.scopeId,
      trust: nextTrust,
      key: keyRes.key,
      abstract: textRes.abstract,
      content: textRes.content ?? null,
      updatedAt: now,
      expiresAt: existing.expiresAt ?? null,
    })
    const updated = getMemoryById(c.db, id)!
    journal(
      c,
      'memory.updated',
      { ref: `M-${id}` },
      {
        memoryId: id,
        horizon: updated.horizon,
        scopeKind: updated.scopeKind,
        scopeId: updated.scopeId,
        trust: updated.trust,
        key: updated.key,
        by: patch.by,
      },
    )
    c.notifyChange?.({
      kind: 'memory',
      memoryId: id,
      ...(updated.scopeKind === 'plan' && /^\d+$/.test(updated.scopeId)
        ? { planId: Number(updated.scopeId) }
        : {}),
    })
    return { ok: true, memory: updated }
  })
}

export function deleteMemory(
  c: Pick<Ctx, 'db' | 'now'> & Partial<Pick<Ctx, 'log' | 'notifyChange'>>,
  id: number,
  by: string,
  opts?: { forbidConfirmed?: boolean },
): { ok: true; id: number } | MemoryMutationError {
  return tx(c.db, () => {
    const existing = getMemoryById(c.db, id)
    if (!existing || existing.status === 'deleted') {
      return { ok: false, status: 404, error: `no such memory ${id}` }
    }
    if (opts?.forbidConfirmed && existing.trust === 'confirmed') {
      return {
        ok: false,
        status: 403,
        error: `cannot delete human-confirmed memory ${id} from an agent tool`,
      }
    }
    const now = c.now()
    markMemoryStatus(c.db, id, 'deleted', now, { clearPromotionProposal: true })
    journal(
      c,
      'memory.deleted',
      { ref: `M-${id}` },
      {
        memoryId: id,
        scopeKind: existing.scopeKind,
        scopeId: existing.scopeId,
        key: existing.key,
        by,
      },
    )
    c.notifyChange?.({
      kind: 'memory',
      memoryId: id,
      ...(existing.scopeKind === 'plan' && /^\d+$/.test(existing.scopeId)
        ? { planId: Number(existing.scopeId) }
        : {}),
    })
    return { ok: true, id }
  })
}

export function archivePlanMemoriesInTx(
  c: Pick<Ctx, 'db' | 'now'> & Partial<Pick<Ctx, 'log' | 'notifyChange'>>,
  planId: number,
  reason: string,
): number {
  const archivedIds = archiveActiveMemoriesForPlan(c.db, planId, c.now())
  if (archivedIds.length === 0) return 0
  journal(
    c,
    'memory.plan_archived',
    {},
    { planId, reason, count: archivedIds.length, memoryIds: archivedIds },
  )
  c.notifyChange?.({ kind: 'memory', planId })
  return archivedIds.length
}

export function proposeMemoryPromotion(
  c: Pick<Ctx, 'db' | 'now'> & Partial<Pick<Ctx, 'log' | 'notifyChange'>>,
  input: {
    sourceMemoryId?: number
    planId?: number
    targetScopeKind: Exclude<MemoryScopeKind, 'plan'>
    targetScopeId?: string
    key: string
    abstract: string
    content?: string
    reason?: string
    by: string
  },
): MemoryMutationResult | MemoryMutationError {
  const targetKind = String(input.targetScopeKind ?? '').trim() as Exclude<MemoryScopeKind, 'plan'>
  if (!MEMORY_LONG_TARGET_SCOPES.includes(targetKind)) {
    return {
      ok: false,
      status: 400,
      error: `targetScopeKind must be one of: ${MEMORY_LONG_TARGET_SCOPES.join(', ')}`,
    }
  }
  const scopeRes = validateScopeAndHorizon({
    scopeKind: targetKind,
    scopeId: input.targetScopeId,
    horizon: 'long',
  })
  if (!scopeRes.ok) return { ok: false, status: 400, error: scopeRes.error }
  const keyRes = normalizeMemoryKey(input.key)
  if (!keyRes.ok) return { ok: false, status: 400, error: keyRes.error }
  const textRes = validateAbstractAndContent({ abstract: input.abstract, content: input.content })
  if (!textRes.ok) return { ok: false, status: 400, error: textRes.error }
  const reason =
    typeof input.reason === 'string' ? input.reason.replace(/\s+/g, ' ').trim().slice(0, 240) : ''

  return tx(c.db, () => {
    const tombstone = findEffectiveDeletedTombstone(c.db, targetKind, scopeRes.scopeId, keyRes.key)
    if (tombstone) {
      journal(
        c,
        'memory.tombstone_blocked',
        { ref: `M-${tombstone.id}` },
        {
          tombstoneId: tombstone.id,
          targetScopeKind: targetKind,
          targetScopeId: scopeRes.scopeId,
          key: keyRes.key,
          by: input.by,
        },
      )
      return {
        ok: false,
        status: 409,
        error: `memory "${keyRes.key}" in ${formatMemoryScopeTag(targetKind, scopeRes.scopeId)} was deleted (tombstone M-${tombstone.id}); cannot propose promotion for a forgotten preference`,
      }
    }
    const now = c.now()
    let source: MemoryRecord | undefined
    if (
      typeof input.sourceMemoryId === 'number' &&
      Number.isInteger(input.sourceMemoryId) &&
      input.sourceMemoryId > 0
    ) {
      source = getMemoryById(c.db, input.sourceMemoryId)
      if (!source || source.status === 'deleted') {
        return { ok: false, status: 404, error: `no such source memory ${input.sourceMemoryId}` }
      }
      if (source.status === 'promoted' || source.status === 'superseded') {
        return { ok: false, status: 409, error: `memory ${source.id} is already ${source.status}` }
      }
      if (
        input.planId !== undefined &&
        (source.scopeKind !== 'plan' || source.scopeId !== String(input.planId))
      ) {
        return {
          ok: false,
          status: 403,
          error: `memory ${source.id} does not belong to plan ${input.planId}`,
        }
      }
    } else if (
      typeof input.planId === 'number' &&
      Number.isInteger(input.planId) &&
      input.planId > 0
    ) {
      const existing = findActiveMemoryByScopeKey(c.db, 'plan', String(input.planId), keyRes.key)
      if (existing) {
        source = existing
      } else {
        const createdRes = saveMemoryInTx(c, {
          horizon: 'short',
          scopeKind: 'plan',
          scopeId: String(input.planId),
          trust: 'note',
          key: keyRes.key,
          abstract: textRes.abstract,
          content: textRes.content,
          sourceKind: 'agent',
          sourceRef: `plan:${input.planId}`,
          createdBy: input.by,
        })
        if (!createdRes.ok) return createdRes
        source = createdRes.memory
      }
    } else {
      return { ok: false, status: 400, error: 'sourceMemoryId or planId is required' }
    }

    if (source.promotionDismissedAt !== undefined) {
      return {
        ok: false,
        status: 409,
        error: `promotion proposal for memory M-${source.id} was already dismissed`,
      }
    }

    const proposal: MemoryPromotionProposal = {
      targetScopeKind: targetKind,
      targetScopeId: scopeRes.scopeId,
      key: keyRes.key,
      abstract: textRes.abstract,
      ...(textRes.content ? { content: textRes.content } : {}),
      ...(reason ? { reason } : {}),
      proposedBy: input.by.trim() || 'agent',
      proposedAt: now,
    }
    setMemoryPromotionProposal(c.db, source.id, JSON.stringify(proposal), now)
    const updated = getMemoryById(c.db, source.id)!
    journal(
      c,
      'memory.promotion_proposed',
      { ref: `M-${source.id}` },
      {
        memoryId: source.id,
        targetScopeKind: proposal.targetScopeKind,
        targetScopeId: proposal.targetScopeId,
        key: proposal.key,
        by: proposal.proposedBy,
      },
    )
    c.notifyChange?.({
      kind: 'memory',
      memoryId: source.id,
      ...(source.scopeKind === 'plan' && /^\d+$/.test(source.scopeId)
        ? { planId: Number(source.scopeId) }
        : {}),
    })
    return { ok: true, memory: updated }
  })
}

export function promoteMemory(
  c: Pick<Ctx, 'db' | 'now'> & Partial<Pick<Ctx, 'log' | 'notifyChange'>>,
  memoryId: number,
  target: {
    scopeKind?: Exclude<MemoryScopeKind, 'plan'>
    scopeId?: string
    key?: string
    abstract?: string
    content?: string
  },
  by: string,
): { ok: true; source: MemoryRecord; promoted: MemoryRecord } | MemoryMutationError {
  return tx(c.db, () => {
    const source = getMemoryById(c.db, memoryId)
    if (!source || source.status === 'deleted') {
      return { ok: false, status: 404, error: `no such memory ${memoryId}` }
    }
    if (source.status === 'promoted') {
      return { ok: false, status: 409, error: `memory ${memoryId} was already promoted` }
    }
    const proposal = source.promotionProposal
    const targetKind = (target.scopeKind ?? proposal?.targetScopeKind ?? 'global') as Exclude<
      MemoryScopeKind,
      'plan'
    >
    if (!MEMORY_LONG_TARGET_SCOPES.includes(targetKind)) {
      return {
        ok: false,
        status: 400,
        error: `target scopeKind must be one of: ${MEMORY_LONG_TARGET_SCOPES.join(', ')}`,
      }
    }
    const targetScopeId =
      target.scopeId !== undefined
        ? target.scopeId
        : targetKind === 'global'
          ? ''
          : (proposal?.targetScopeId ?? '')

    const saved = saveMemoryInTx(c, {
      horizon: 'long',
      scopeKind: targetKind,
      scopeId: targetScopeId,
      trust: 'confirmed',
      key: target.key ?? proposal?.key ?? source.key,
      abstract: target.abstract ?? proposal?.abstract ?? source.abstract,
      content:
        target.content !== undefined ? target.content : (proposal?.content ?? source.content),
      sourceKind: 'human',
      sourceRef: `memory:${source.id}`,
      createdBy: by,
    })
    if (!saved.ok) return saved

    const now = c.now()
    markMemoryStatus(c.db, source.id, 'promoted', now, {
      promotedToId: saved.memory.id,
      clearPromotionProposal: true,
    })
    const updatedSource = getMemoryById(c.db, source.id)!
    journal(
      c,
      'memory.promoted',
      { ref: `M-${source.id}` },
      {
        sourceMemoryId: source.id,
        promotedMemoryId: saved.memory.id,
        targetScopeKind: saved.memory.scopeKind,
        targetScopeId: saved.memory.scopeId,
        key: saved.memory.key,
        by,
      },
    )
    c.notifyChange?.({
      kind: 'memory',
      memoryId: saved.memory.id,
      ...(source.scopeKind === 'plan' && /^\d+$/.test(source.scopeId)
        ? { planId: Number(source.scopeId) }
        : {}),
    })
    return { ok: true, source: updatedSource, promoted: saved.memory }
  })
}

export function dismissMemoryPromotion(
  c: Pick<Ctx, 'db' | 'now'> & Partial<Pick<Ctx, 'log' | 'notifyChange'>>,
  memoryId: number,
  by: string,
): MemoryMutationResult | MemoryMutationError {
  return tx(c.db, () => {
    const source = getMemoryById(c.db, memoryId)
    if (!source || source.status === 'deleted') {
      return { ok: false, status: 404, error: `no such memory ${memoryId}` }
    }
    const now = c.now()
    markMemoryPromotionDismissed(c.db, memoryId, now)
    if (source.createdBy === 'consolidation' && source.trust === 'note') {
      markMemoryStatus(c.db, memoryId, 'deleted', now, { clearPromotionProposal: true })
    }
    const updated = getMemoryById(c.db, memoryId)!
    journal(c, 'memory.promotion_dismissed', { ref: `M-${memoryId}` }, { memoryId, by })
    c.notifyChange?.({
      kind: 'memory',
      memoryId,
      ...(source.scopeKind === 'plan' && /^\d+$/.test(source.scopeId)
        ? { planId: Number(source.scopeId) }
        : {}),
    })
    return { ok: true, memory: updated }
  })
}

export function listAllMemories(
  db: Db,
  filter?: Parameters<typeof listMemoryRecords>[1],
): MemoryRecord[] {
  return listMemoryRecords(db, filter)
}

export function buildPlanQuestionMemoryKey(input: {
  questionId?: string
  answerQuestionId?: string
  index?: number
}): string {
  const rawId = (input.answerQuestionId || `q${(input.index ?? 0) + 1}`)
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, '_')
    .replace(/^_+|_+$/g, '')
    .slice(0, 32)
  const qTag = (input.questionId ?? '')
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, '')
    .slice(0, 12)
  const suffix = [rawId || 'item', qTag].filter(Boolean).join('_').slice(0, 48)
  return `plan.q_${suffix || 'item'}`
}

export function inferQuestionMemoryKey(input: {
  questionId?: string
  title?: string
  prompts: readonly string[]
  firstQuestionId?: string
  answerText?: string
}): string {
  const combined =
    `${input.title ?? ''} ${input.prompts.join(' ')} ${input.answerText ?? ''}`.toLowerCase()
  if (/commit\s*style|commit.*风格|提交规范|commit\s*格式/.test(combined)) return 'git.commit_style'
  if (/\bpush\b|推送/.test(combined)) return 'git.push_policy'
  if (/branch|分支/.test(combined)) return 'git.branch_policy'
  if (/真机|模拟器|device|iphone|udid|simulator/.test(combined)) return 'verify.device'
  if (/复验|验证方式|verify/.test(combined)) return 'verify.strategy'
  if (/白名单|allowlist|写仓|跨组|允许.*改/.test(combined)) return 'repo.write_scope'
  if (/验收|重批|approval|pending_acceptance/.test(combined)) return 'workflow.approval_policy'

  const rawId = (input.firstQuestionId || input.questionId || 'decision')
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, '_')
    .replace(/^_+|_+$/g, '')
    .slice(0, 32)
  const qTag = (input.questionId ?? '')
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, '')
    .slice(0, 12)
  const suffix = [rawId || 'item', qTag].filter(Boolean).join('_').slice(0, 48)
  return `plan.q_${suffix || 'item'}`
}
