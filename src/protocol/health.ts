export type MainSessionStatus = 'active' | 'degraded'

/** Which code the Hub process loaded, snapshotted once at startup (see `server/serve.ts`). */
export interface HubBuildInfo {
  /** Full commit SHA of the checkout this process loaded, or null when it could not be determined. */
  commit: string | null
  /** Whether tracked files in that checkout had uncommitted changes when the process started. */
  dirty: boolean
  /** Epoch ms when the process started. */
  startedAt: number
  /** Whether main_session (routing, role sessions, plan sessions) is active or degraded. */
  mainSessionStatus?: MainSessionStatus
  /** Structured reasons when main_session is degraded (empty when active). */
  degradedReasons?: string[]
}
