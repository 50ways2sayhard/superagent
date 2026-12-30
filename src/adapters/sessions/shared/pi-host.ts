// Shared pi-durable host helpers for PiMainSession, PiRoleSessions, and PiPlanSessions.
// Re-exports core conversation/watcher primitives alongside the keyed PiSessionPool helper.
export {
  DEFAULT_COMPACTION_WATERMARK,
  PI_BACKGROUND_CTX,
  SubmissionWatcher,
  buildLowWatermarkCompactionSettings,
  computeCompactionPolicyForContextWindow,
  extractPiContextMetrics,
  formatSubmissionDetail,
  inspectConversationContext,
  openPiConversation,
  syncModelConfig,
  type OpenedPiConversation,
  type PiModelTarget,
  type PiSqliteStorage,
  type SubmissionWatchCallbacks,
} from './pi-host-core.ts'

export {
  PiSessionPool,
  type EnsurePiSessionSpec,
  type PiSessionEntry,
  type PiSessionPoolOptions,
  type PiSessionTurnSpec,
} from './pi-session-pool.ts'
