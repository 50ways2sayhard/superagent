// Shared keyed multi-session pool helper for PiPlanSessions and PiRoleSessions.
// Owns the active session map, SubmissionWatcher, open state, MCP refresher wiring,
// pre-turn prefix freezing, submission watching, and harness/MCP teardown.
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import type { ImageContent, TextContent } from '@earendil-works/pi-ai'
import type { Models } from '@earendil-works/pi-ai/models'
import type {
  Conversation,
  Extension,
  Harness,
  HarnessSettings,
  Registry,
  Submission,
} from '@earendil-works/pi-durable'
import type { ThinkingLevel } from '../../../config/defaults.ts'
import type { McpSessionBridge } from '../../../domain/integration.ts'
import type { LiveSessionContextMetrics } from '../../../protocol/context.ts'
import {
  createMcpCodemodeBundle,
  createMcpToolsRefresher,
  type McpCodemodeBundle,
  type McpRefreshTarget,
} from './mcp-codemode.ts'
import {
  PI_BACKGROUND_CTX,
  SubmissionWatcher,
  inspectConversationContext,
  openPiConversation,
  syncModelConfig,
  type PiModelTarget,
  type SubmissionWatchCallbacks,
} from './pi-host-core.ts'
import { PrefixWindowFreezer } from './prefix-freeze.ts'

const ctx = PI_BACKGROUND_CTX

export interface PiSessionEntry<TMeta> {
  key: string
  meta: TMeta
  harness: Harness
  root: Conversation
  registry: Registry
  mcpBundle?: McpCodemodeBundle
  prefixFreezer: PrefixWindowFreezer
  thinkingLevel?: ThinkingLevel
}

export interface PiSessionPoolOptions<TMeta> {
  dir: string
  models: Models
  settings?: HarnessSettings
  onReport?: (report: unknown) => void
  notOpenError?: string
  getMcpServerIds: (entry: PiSessionEntry<TMeta>) => readonly string[]
}

export interface EnsurePiSessionSpec<TMeta> {
  key: string
  cachedModel?: PiModelTarget
  create: (prefixFreezer: PrefixWindowFreezer) => {
    meta: TMeta
    cwd: string
    model: PiModelTarget
    extension: Extension
    mcp?: {
      serverIds: readonly string[]
      isReadOnly: () => boolean
    }
  }
}

export interface PiSessionTurnSpec {
  content: string | (TextContent | ImageContent)[]
  requestId: string
  entry: { kind: string; data: unknown }
  readConfirmedMemories: () => string | undefined
  watch: Omit<SubmissionWatchCallbacks, 'isCancelled'> & {
    isCancelled?: () => boolean
  }
}

export class PiSessionPool<TMeta> {
  private dir: string
  private models: Models
  private settings: HarnessSettings
  private onReport: (report: unknown) => void
  private notOpenError: string
  private opened = false
  private sessions = new Map<string, PiSessionEntry<TMeta>>()
  private watcher = new SubmissionWatcher()
  private getBridge: (() => McpSessionBridge | undefined) | undefined
  private unsubMcp: (() => void) | undefined
  private readonly mcpRefresher: () => Promise<void>

  constructor(opts: PiSessionPoolOptions<TMeta>) {
    this.dir = opts.dir
    this.models = opts.models
    this.settings = opts.settings ?? {}
    this.onReport = opts.onReport ?? (() => {})
    this.notOpenError = opts.notOpenError ?? 'sessions not open'
    this.mcpRefresher = createMcpToolsRefresher({
      getBridge: () => this.getBridge?.(),
      collectTargets: () => {
        const targets: McpRefreshTarget[] = []
        for (const [key, entry] of this.sessions.entries()) {
          const bundle = entry.mcpBundle
          if (!bundle) continue
          targets.push({
            serverIds: opts.getMcpServerIds(entry),
            isActive: () => this.sessions.get(key) === entry,
            install: (toolSets) => {
              entry.registry.install(bundle.buildToolsExtension(toolSets))
            },
          })
        }
        return targets
      },
    })
  }

  get isOpen(): boolean {
    return this.opened
  }

  assertOpen(): void {
    if (!this.opened) throw new Error(this.notOpenError)
  }

  keys(): IterableIterator<string> {
    return this.sessions.keys()
  }

  clearWatcherKey(key: string): void {
    this.watcher.clearKey(key)
  }

  bindMcpBridge(getBridge: () => McpSessionBridge | undefined): void {
    this.getBridge = getBridge
    this.unsubMcp?.()
    const bridge = getBridge()
    this.unsubMcp = bridge?.subscribeChanged?.(() => {
      void this.refreshAllMcpTools()
    })
  }

  refreshAllMcpTools(): Promise<void> {
    return this.mcpRefresher()
  }

  async open(): Promise<void> {
    mkdirSync(this.dir, { recursive: true })
    this.watcher.open()
    this.opened = true
  }

  syncAllModels(
    resolveTarget: (entry: PiSessionEntry<TMeta>) => PiModelTarget | undefined,
    onError?: (entry: PiSessionEntry<TMeta>, error: unknown) => void,
  ): void {
    for (const entry of this.sessions.values()) {
      const target = resolveTarget(entry)
      if (!target) continue
      void syncModelConfig(entry, target).catch((error) => {
        onError?.(entry, error)
      })
    }
  }

  async ensureSession(spec: EnsurePiSessionSpec<TMeta>): Promise<PiSessionEntry<TMeta>> {
    this.assertOpen()
    const existing = this.sessions.get(spec.key)
    if (existing) {
      if (spec.cachedModel) {
        await syncModelConfig(existing, spec.cachedModel)
      }
      return existing
    }

    const prefixFreezer = new PrefixWindowFreezer()
    const init = spec.create(prefixFreezer)
    const bridge = this.getBridge?.()
    let mcpBundle: McpCodemodeBundle | undefined
    if (bridge && init.mcp) {
      const serverIds = init.mcp.serverIds
      const initialToolSets = serverIds.length ? await bridge.toolsForServers([...serverIds]) : []
      mcpBundle = createMcpCodemodeBundle({
        bridge,
        isReadOnly: init.mcp.isReadOnly,
        initialToolSets,
        prefixFreezer,
      })
    }
    const opened = await openPiConversation({
      dbPath: join(this.dir, spec.key, 'session.sqlite'),
      cwd: init.cwd,
      models: this.models,
      model: init.model,
      extension: init.extension,
      extraExtensions: mcpBundle
        ? [mcpBundle.toolsExtension, mcpBundle.guardExtension, mcpBundle.codemodeExtension]
        : undefined,
      settings: this.settings,
      onReport: this.onReport,
    })
    const entry: PiSessionEntry<TMeta> = {
      key: spec.key,
      meta: init.meta,
      harness: opened.harness,
      root: opened.root,
      registry: opened.registry,
      ...(mcpBundle ? { mcpBundle } : {}),
      prefixFreezer,
      thinkingLevel: opened.thinkingLevel,
    }
    this.sessions.set(spec.key, entry)
    return entry
  }

  async submitTurn(entry: PiSessionEntry<TMeta>, spec: PiSessionTurnSpec): Promise<Submission> {
    const { root } = entry
    try {
      await entry.prefixFreezer.syncBeforeTurn(
        root,
        [
          {
            key: 'adaptive_memories',
            label: 'Confirmed Memories',
            readLive: spec.readConfirmedMemories,
          },
          ...(entry.mcpBundle
            ? [
                {
                  key: 'codemode',
                  label: 'MCP Tools',
                  compareToRawSection: false,
                  readLive: () => entry.mcpBundle!.describeLiveState(),
                },
              ]
            : []),
        ],
        ctx,
      )
    } catch {
      // Prefix sync must never block card delivery.
    }
    const sub = await root.submit(
      {
        type: 'input',
        content: spec.content,
        requestId: spec.requestId,
        whenBusy: 'steer',
        entry: { kind: spec.entry.kind, data: spec.entry.data as never },
      },
      ctx,
    )
    this.watcher.watch(entry.key, sub, {
      ...spec.watch,
      isCancelled: () => !this.opened || Boolean(spec.watch.isCancelled?.()),
    })
    return sub
  }

  async inspectContext(
    keyOrMatch: string | ((entry: PiSessionEntry<TMeta>) => boolean),
  ): Promise<LiveSessionContextMetrics | undefined> {
    if (typeof keyOrMatch === 'string') {
      return inspectConversationContext(this.sessions.get(keyOrMatch)?.root)
    }
    for (const entry of this.sessions.values()) {
      if (keyOrMatch(entry)) return inspectConversationContext(entry.root)
    }
    return undefined
  }

  async evictMatching(
    predicate: (entry: PiSessionEntry<TMeta>) => boolean,
    opts?: {
      onEvict?: (entry: PiSessionEntry<TMeta>) => void
      onError?: (entry: PiSessionEntry<TMeta>, error: unknown) => void
    },
  ): Promise<string[]> {
    const evictedKeys: string[] = []
    const closing: Promise<void>[] = []
    for (const [key, entry] of [...this.sessions.entries()]) {
      if (!predicate(entry)) continue
      evictedKeys.push(key)
      opts?.onEvict?.(entry)
      this.sessions.delete(key)
      this.watcher.clearKey(key)
      closing.push(
        Promise.resolve(entry.harness.close(ctx))
          .finally(() => entry.mcpBundle?.dispose())
          .catch((error) => {
            opts?.onError?.(entry, error)
          }),
      )
    }
    await Promise.all(closing)
    return evictedKeys
  }

  async close(): Promise<void> {
    this.opened = false
    this.unsubMcp?.()
    this.unsubMcp = undefined
    this.watcher.close()
    await Promise.all(
      [...this.sessions.values()].map(async (s) => {
        await s.harness.close(ctx)
        await s.mcpBundle?.dispose()
      }),
    )
    this.sessions.clear()
  }
}
