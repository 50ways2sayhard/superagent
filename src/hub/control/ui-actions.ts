// Scoped `ui.action` push broker + per-trigger `uiLinks` buffer (C2).
// Directs live UI actions strictly to the originating `clientSessionId` (never broadcasting
// across windows) and records clickable `UiActionLink` chips onto conversation replies.
import { randomUUID } from 'node:crypto'

export type UiActionKind =
  | 'open_file'
  | 'open_directory'
  | 'open_diff'
  | 'open_terminal'
  | 'open_preview'
  | 'open_ticket'
  | 'open_plan'
  | 'navigate'
  | 'update_prefs'

export interface UiActionEvent {
  actionId: string
  clientSessionId?: string
  kind: UiActionKind
  label?: string
  payload: Record<string, unknown>
  at: number
}

export interface UiActionLink {
  kind: UiActionKind
  label: string
  payload: Record<string, unknown>
}

export interface UiActionBroker {
  subscribe(login: string, clientSessionId: string, fn: (ev: UiActionEvent) => void): () => void
  dispatch(ev: Omit<UiActionEvent, 'actionId' | 'at'> & { login: string }): {
    action: UiActionEvent
    delivered: number
  }
  recordLink(triggerId: string, link: UiActionLink): void
  takeLinks(triggerId: string): UiActionLink[]
}

const MAX_LINKS_PER_TRIGGER = 10

function sessionKey(login: string, clientSessionId: string): string | null {
  const user = login.trim()
  const sid = clientSessionId.trim()
  if (!user || !sid) return null
  return `${user}\0${sid}`
}

export function createUiActionBroker(now: () => number): UiActionBroker {
  const subsBySession = new Map<string, Set<(ev: UiActionEvent) => void>>()
  const linksByTrigger = new Map<string, UiActionLink[]>()

  return {
    subscribe(login: string, clientSessionId: string, fn: (ev: UiActionEvent) => void) {
      const key = sessionKey(login, clientSessionId)
      if (!key) return () => {}
      let set = subsBySession.get(key)
      if (!set) {
        set = new Set()
        subsBySession.set(key, set)
      }
      set.add(fn)
      return () => {
        const cur = subsBySession.get(key)
        if (!cur) return
        cur.delete(fn)
        if (cur.size === 0) subsBySession.delete(key)
      }
    },

    dispatch(ev) {
      const action: UiActionEvent = {
        actionId: `ui-${randomUUID().slice(0, 12)}`,
        ...(ev.clientSessionId ? { clientSessionId: ev.clientSessionId } : {}),
        kind: ev.kind,
        ...(ev.label ? { label: ev.label } : {}),
        payload: ev.payload,
        at: now(),
      }
      let delivered = 0
      const key = action.clientSessionId ? sessionKey(ev.login, action.clientSessionId) : null
      if (key) {
        const targets = subsBySession.get(key)
        if (targets) {
          for (const fn of targets) {
            try {
              fn(action)
              delivered++
            } catch {
              // Isolate subscriber errors so other actions continue.
            }
          }
        }
      }
      return { action, delivered }
    },

    recordLink(triggerId: string, link: UiActionLink) {
      const tid = triggerId.trim()
      if (!tid) return
      const list = linksByTrigger.get(tid) ?? []
      if (list.length >= MAX_LINKS_PER_TRIGGER) return
      const key = `${link.kind}:${JSON.stringify(link.payload)}`
      if (list.some((existing) => `${existing.kind}:${JSON.stringify(existing.payload)}` === key))
        return
      list.push(link)
      linksByTrigger.set(tid, list)
    },

    takeLinks(triggerId: string) {
      const tid = triggerId.trim()
      if (!tid) return []
      const list = linksByTrigger.get(tid) ?? []
      linksByTrigger.delete(tid)
      return list
    },
  }
}
