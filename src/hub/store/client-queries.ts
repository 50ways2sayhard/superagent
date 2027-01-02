// Read/write queries used by the Client API gateway (`src/api/`), delegating strictly to
// `src/hub/repos/*` so `src/api/` has zero direct SQLite or repository imports.
import { realpathSync } from 'node:fs'
import { resolve } from 'node:path'
import type { Trigger } from '../../domain/trigger.ts'
import type { ContextItem, TicketTodoItem } from '../../protocol/assignment.ts'
import type { ProjectConfig } from '../../config/defaults.ts'
import type { TicketPlacement } from '../engine/context.ts'
import { findProjectByRef, projectWorkspaceOf } from '../shared/projects.ts'
import type { Db } from './db.ts'
import {
  getFirstWorkAssignmentId,
  listNonProgressReportDiffTargetsForPlan,
  listNonProgressReportDiffTargetsForTicket,
  listTicketActivityAfter,
} from '../repos/assignments.ts'
import { listPlanWorkspaceTargetPaths } from '../repos/hooks.ts'
import { getPlanOwner, listPlanArtifactDiffTargets } from '../repos/plans.ts'
import {
  extractUserFacingConversationText,
  listCliMessagesAfter,
  listRouterConversationRowsForTrigger,
} from '../repos/conversations.ts'
import {
  hasPendingRetryEffect,
  hasUnsentOutboxOrRelayForTicket,
  listSentOutboxForTicket,
} from '../repos/effects.ts'
import { getLatestStartedAssignee } from '../repos/journal.ts'
import {
  addSubscription,
  getMaxTicketInputReceivedAt,
  getTicketMandateAndCreatedAt,
  getTicketPlacementRaw,
  listClientSubscribedThreads,
  listTicketInitiatorsByIds,
  listTicketInputsWithTriggers,
  ticketExists,
} from '../repos/tickets.ts'
import { getTriggerDataAndReceivedAt, getTriggerRecord } from '../repos/triggers.ts'
import { countTicketTodos, listLiveTicketsWithOpenTodos, listTicketTodos } from '../repos/todos.ts'
import {
  conversationItemById,
  conversationItemByIdForOwner,
  readConversationPage,
  type ConversationItem,
  type ConversationPage,
  type ConversationPageOptions,
} from './conversation.ts'

export interface TicketInputEntry {
  id: string
  author: string
  source: string
  text: string
  url: string
  title?: string
  assignmentId?: string
  images?: { data: string; mimeType: string; bytes: number }[]
  imageCount?: number
  at: number
}

export interface ClientApiQueries {
  ticketExists(ticketId: string): boolean
  getTicketPlacement(ticketId: string): TicketPlacement | null
  listTicketInitiatorsByIds(ticketIds: readonly string[]): Map<string, string>
  getTriggerActorLogin(triggerId: string): string | undefined
  ensureTicketSubscription(ticketId: string, thread: string): void
  listClientThreads(ticketId: string): string[]
  latestAssignee(ticketId: string): unknown
  listTicketActivity(
    ticketId: string,
    after: number,
    limit?: number,
  ): ReturnType<typeof listTicketActivityAfter>
  listTicketMessages(
    ticketId: string,
    after: number,
    opts?: { limit?: number },
  ): { id: number; body: string; at: number }[]
  listDirectReplyMessages(
    triggerId: string,
    after: number,
  ): { id: number; body: string; at: number }[]
  listTicketInputs(
    ticketId: string,
    after?: number,
    opts?: { limit?: number; excludeImages?: boolean },
  ): TicketInputEntry[]
  hasPendingRetry(ticketId: string): boolean
  hasUnsentOutput(ticketId: string): boolean
  readConversationPage(opts?: ConversationPageOptions): ConversationPage
  conversationItemById(id: number): ConversationItem | undefined
  conversationItemByIdForOwner(id: number, ownerLogin: string): ConversationItem | undefined
  listAuthorizedDiffRoots(
    user: { login: string; admin: boolean },
    opts: { planId?: number; ticketId?: string },
  ): string[]
  listTicketTodos(ticketId: string): TicketTodoItem[]
  countTicketTodos(ticketId: string): { open: number; total: number }
  findOpenTodosForRepoRoot(
    repoRoot: string,
    explicitTicketId?: string,
  ): { openCount: number; ticketId?: string } | null
}

export function createClientApiQueries(
  db: Db,
  getProjects: () => ProjectConfig[],
  now?: () => number,
): ClientApiQueries {
  const listClientThreads = (ticketId: string): string[] =>
    listClientSubscribedThreads(db, ticketId, { excludeMain: true })

  return {
    ticketExists(ticketId: string): boolean {
      return ticketExists(db, ticketId)
    },

    getTicketPlacement(ticketId: string): TicketPlacement | null {
      return getTicketPlacementRaw<TicketPlacement>(db, ticketId) ?? null
    },

    listTicketInitiatorsByIds(ticketIds: readonly string[]): Map<string, string> {
      return listTicketInitiatorsByIds(db, ticketIds)
    },

    getTriggerActorLogin(triggerId: string): string | undefined {
      const login = getTriggerRecord(db, triggerId)?.trigger?.actor?.login
      return typeof login === 'string' && login.trim() ? login.trim() : undefined
    },

    ensureTicketSubscription(ticketId: string, thread: string): void {
      addSubscription(db, ticketId, thread)
    },

    listClientThreads,

    latestAssignee(ticketId: string): unknown {
      const s = getLatestStartedAssignee(db, ticketId)
      return s ? JSON.parse(s.assigneeJson) : undefined
    },

    listTicketActivity(ticketId: string, after: number, limit?: number) {
      return listTicketActivityAfter(db, ticketId, after, limit)
    },

    listTicketMessages(ticketId: string, after: number, opts?: { limit?: number }) {
      const threads = listClientThreads(ticketId)
      if (threads.length > 0) {
        return listCliMessagesAfter(db, threads, after, opts?.limit)
      }
      return listSentOutboxForTicket(db, ticketId, { afterId: after, limit: opts?.limit })
    },

    listDirectReplyMessages(triggerId: string, after: number) {
      const rows = listRouterConversationRowsForTrigger(db, triggerId, after)
      const out: { id: number; body: string; at: number }[] = []
      for (const row of rows) {
        const body = extractUserFacingConversationText(row.body)
        if (!body) continue
        out.push({ id: row.id, body, at: row.at })
      }
      return out
    },

    listTicketInputs(
      ticketId: string,
      after?: number,
      opts?: { limit?: number; excludeImages?: boolean },
    ): TicketInputEntry[] {
      const ticket = getTicketMandateAndCreatedAt(db, ticketId)
      if (!ticket) return []
      type InputImage = { data: string; mimeType: string; bytes: number }
      const inputs: TicketInputEntry[] = []
      let lastAt = ticket.createdAt
      const excludeImages = opts?.excludeImages === true
      const push = (
        id: string,
        item: ContextItem,
        at: number,
        images?: InputImage[],
        assignmentId?: string | null,
        imageCount?: number,
      ) => {
        inputs.push({
          id,
          author: item.author,
          source: item.source,
          text: item.text,
          url: item.url,
          ...(item.title ? { title: item.title } : {}),
          ...(assignmentId ? { assignmentId } : {}),
          ...(images?.length ? { images } : {}),
          ...(typeof imageCount === 'number' && imageCount > 0 ? { imageCount } : {}),
          at,
        })
        lastAt = Math.max(lastAt, at)
      }
      const metaImages = (meta: Record<string, unknown>): InputImage[] =>
        (Array.isArray(meta.images) ? (meta.images as InputImage[]) : [])
          .filter((img) => typeof img.data === 'string')
          .map(({ data, mimeType, bytes }) => ({ data, mimeType, bytes }))
      if (after === undefined) {
        const originId = (JSON.parse(ticket.mandate) as { triggerId?: string }).triggerId
        const origin = originId
          ? getTriggerDataAndReceivedAt(db, originId, { excludeImages })
          : undefined
        if (origin) {
          const t = JSON.parse(origin.data) as Trigger
          const originImages = excludeImages ? undefined : metaImages(t.meta)
          const originImageCount = excludeImages ? (origin.imageCount ?? 0) : 0
          if (t.text || originImages?.length || originImageCount > 0) {
            const initialAssignmentId = getFirstWorkAssignmentId(db, ticketId)
            push(
              `trigger:${originId}`,
              {
                source: t.source,
                author: t.actor.login,
                url: String(t.meta.url ?? t.threadUrl),
                ...(typeof t.meta.title === 'string' ? { title: t.meta.title } : {}),
                text: t.text,
              },
              origin.receivedAt,
              originImages,
              initialAssignmentId,
              originImageCount,
            )
          }
        }
      }
      const remainingLimit =
        typeof opts?.limit === 'number' && Number.isFinite(opts.limit) && opts.limit > 0
          ? Math.max(0, Math.floor(opts.limit) - inputs.length)
          : undefined
      if (remainingLimit === 0) {
        return inputs
      }
      const rows = listTicketInputsWithTriggers(db, ticketId, after, {
        ...(remainingLimit !== undefined ? { limit: remainingLimit } : {}),
        excludeImages,
      })
      if (after !== undefined && rows.some((r) => r.receivedAt === null)) {
        const originId = (JSON.parse(ticket.mandate) as { triggerId?: string }).triggerId
        const prevMaxAt = getMaxTicketInputReceivedAt(db, ticketId, after, originId)
        if (prevMaxAt !== null) {
          lastAt = Math.max(lastAt, prevMaxAt)
        }
      }
      for (const r of rows) {
        const images =
          !excludeImages && r.triggerData
            ? metaImages((JSON.parse(r.triggerData) as Trigger).meta)
            : undefined
        const effectiveAssignmentId = r.assignmentId ?? (r.roleClaimedAt !== null ? 'role' : null)
        push(
          `input:${r.id}`,
          r.item,
          r.receivedAt ?? lastAt,
          images,
          effectiveAssignmentId,
          excludeImages ? r.imageCount : undefined,
        )
      }
      return inputs.sort((a, b) => a.at - b.at)
    },

    hasPendingRetry(ticketId: string): boolean {
      return hasPendingRetryEffect(db, ticketId)
    },

    hasUnsentOutput(ticketId: string): boolean {
      return hasUnsentOutboxOrRelayForTicket(db, ticketId)
    },

    readConversationPage(opts?: ConversationPageOptions): ConversationPage {
      return readConversationPage(db, {
        ...opts,
        projects: opts?.projects ?? getProjects(),
        now: opts?.now ?? now?.(),
      })
    },

    conversationItemById(id: number): ConversationItem | undefined {
      return conversationItemById(db, id)
    },

    conversationItemByIdForOwner(id: number, ownerLogin: string): ConversationItem | undefined {
      return conversationItemByIdForOwner(db, id, ownerLogin)
    },

    listAuthorizedDiffRoots(
      user: { login: string; admin: boolean },
      opts: { planId?: number; ticketId?: string },
    ): string[] {
      if (user.admin) return []
      const roots = new Set<string>()
      if (typeof opts.planId === 'number' && Number.isInteger(opts.planId) && opts.planId > 0) {
        const plan = getPlanOwner(db, opts.planId)
        if (plan && plan.initiator === user.login) {
          for (const t of listPlanArtifactDiffTargets(db, plan.id)) {
            roots.add(t.repoPath)
          }
          for (const path of listPlanWorkspaceTargetPaths(db, plan.id)) {
            roots.add(path)
          }
          for (const t of listNonProgressReportDiffTargetsForPlan(db, plan.id)) {
            roots.add(t.repoPath)
          }
        }
      }
      const tid = opts.ticketId?.trim()
      if (tid) {
        const initiator = listTicketInitiatorsByIds(db, [tid]).get(tid)
        if (initiator && initiator === user.login) {
          for (const t of listNonProgressReportDiffTargetsForTicket(db, tid)) {
            roots.add(t.repoPath)
          }
        }
      }
      return [...roots]
    },

    listTicketTodos(ticketId: string): TicketTodoItem[] {
      return listTicketTodos(db, ticketId)
    },

    countTicketTodos(ticketId: string): { open: number; total: number } {
      return countTicketTodos(db, ticketId)
    },

    findOpenTodosForRepoRoot(
      repoRoot: string,
      explicitTicketId?: string,
    ): { openCount: number; ticketId?: string } | null {
      const normalizeDir = (p: string): string => {
        const trimmed = p.trim()
        if (!trimmed) return ''
        try {
          return realpathSync(resolve(trimmed))
        } catch {
          return resolve(trimmed)
        }
      }
      const targetRoot = normalizeDir(repoRoot)
      if (!targetRoot) return null
      const liveRows = listLiveTicketsWithOpenTodos(db)
      const explicitId = explicitTicketId?.trim()

      if (explicitId) {
        const row = liveRows.find((r) => r.ticketId === explicitId)
        if (!row) return null
        const ticketDirs = new Set<string>()
        for (const d of row.workspaceDirs) {
          const norm = normalizeDir(d)
          if (norm) ticketDirs.add(norm)
        }
        const projects = getProjects()
        if (row.placementRaw) {
          try {
            const p = JSON.parse(row.placementRaw) as TicketPlacement & { workspaceDir?: string }
            if (typeof p.workspaceDir === 'string' && p.workspaceDir.trim()) {
              const norm = normalizeDir(p.workspaceDir)
              if (norm) ticketDirs.add(norm)
            }
            const proj = findProjectByRef(projects, { id: p.projectId, name: p.project })
            const projWs = proj ? projectWorkspaceOf(proj) : undefined
            if (projWs?.kind === 'local' && projWs.path) {
              const norm = normalizeDir(projWs.path)
              if (norm) ticketDirs.add(norm)
            }
          } catch {
            // Ignore malformed placement JSON.
          }
        }
        return ticketDirs.has(targetRoot)
          ? { openCount: row.openCount, ticketId: row.ticketId }
          : null
      }

      let totalOpen = 0
      let firstTicketId: string | undefined
      for (const row of liveRows) {
        const candidateDirs = new Set<string>()
        for (const d of row.workspaceDirs) {
          const norm = normalizeDir(d)
          if (norm) candidateDirs.add(norm)
        }
        if (row.placementRaw) {
          try {
            const p = JSON.parse(row.placementRaw) as TicketPlacement & { workspaceDir?: string }
            if (typeof p.workspaceDir === 'string' && p.workspaceDir.trim()) {
              const norm = normalizeDir(p.workspaceDir)
              if (norm) candidateDirs.add(norm)
            }
          } catch {
            // Ignore malformed placement JSON.
          }
        }
        if (candidateDirs.has(targetRoot)) {
          totalOpen += row.openCount
          firstTicketId ??= row.ticketId
        }
      }
      return totalOpen > 0 ? { openCount: totalOpen, ticketId: firstTicketId } : null
    },
  }
}
