// Shared external watch & scheduled wakeup tools (`watch_external`, `unwatch_external`,
// `list_watches`, `schedule_wakeup`, `cancel_wakeup`) for Plan and Role sessions.
import { arr, num, obj, oneOf, opt, str } from '@earendil-works/pi-schema'
import { defineTool, type ToolRegistration } from '@earendil-works/pi-durable'

export interface WatchExternalArgs {
  integrationId: string
  mode: 'mcp_poll' | 'webhook'
  label: string
  tool?: string
  arguments?: Record<string, unknown>
  extractPath?: string
  condition?: 'equals' | 'not_equals' | 'contains' | 'changed'
  expected?: string
  artifactRef?: string
  threadId?: string
  events?: string[]
  triggerMode?: 'once' | 'continuous'
  intervalSec?: number
}

export interface WatchWakeupToolsOptions {
  watchExternal?: (args: WatchExternalArgs) => unknown
  unwatchExternal?: (args: { watchId: string }) => unknown
  listWatches?: () => unknown
  scheduleWakeup?: (args: {
    key: string
    about: string
    afterSeconds?: number
    at?: string
  }) => unknown
  cancelWakeup?: (args: { key: string }) => unknown
  descriptions?: {
    watchExternal?: string
    unwatchExternal?: string
    listWatches?: string
    scheduleWakeup?: string
    cancelWakeup?: string
  }
}

const jsonOut = (value: unknown, pretty = false) => ({
  output: [
    {
      type: 'text' as const,
      text: pretty ? JSON.stringify(value, null, 2) : JSON.stringify(value),
    },
  ],
})

export function createWatchWakeupTools(opts: WatchWakeupToolsOptions): ToolRegistration[] {
  const watchExternalTool = defineTool({
    name: 'watch_external',
    description:
      opts.descriptions?.watchExternal ??
      'Register a zero-token external watch that wakes this session when matched (`mcp_poll` or `webhook`).',
    parameters: obj({
      integrationId: str(),
      mode: oneOf(['mcp_poll', 'webhook'] as const),
      label: str(),
      tool: opt(str()),
      argumentsJson: opt(str({ description: 'JSON object string of arguments for the MCP tool.' })),
      extractPath: opt(str()),
      condition: opt(oneOf(['equals', 'not_equals', 'contains', 'changed'] as const)),
      expected: opt(str()),
      artifactRef: opt(str()),
      threadId: opt(str()),
      events: opt(arr(str())),
      triggerMode: opt(oneOf(['once', 'continuous'] as const)),
      intervalSec: opt(num()),
    }),
    replay: 'safe',
    execute: async (args) => {
      let parsedArgs: Record<string, unknown> = {}
      if (args.argumentsJson?.trim()) {
        try {
          const p = JSON.parse(args.argumentsJson)
          if (p && typeof p === 'object' && !Array.isArray(p))
            parsedArgs = p as Record<string, unknown>
        } catch (e) {
          return jsonOut({
            ok: false,
            error: `invalid argumentsJson: ${e instanceof Error ? e.message : String(e)}`,
          })
        }
      }
      const { argumentsJson: _raw, ...rest } = args
      return jsonOut(
        opts.watchExternal
          ? opts.watchExternal({ ...rest, arguments: parsedArgs })
          : { ok: false, error: 'watch_external unavailable' },
      )
    },
  })

  const unwatchExternalTool = defineTool({
    name: 'unwatch_external',
    description:
      opts.descriptions?.unwatchExternal ?? 'Cancel an active external watch by watchId.',
    parameters: obj({ watchId: str() }),
    replay: 'safe',
    execute: async (args) =>
      jsonOut(
        opts.unwatchExternal
          ? opts.unwatchExternal(args)
          : { ok: false, error: 'unwatch_external unavailable' },
      ),
  })

  const listWatchesTool = defineTool({
    name: 'list_watches',
    description:
      opts.descriptions?.listWatches ??
      'List active external watches and pending scheduled wakeups.',
    parameters: obj({}),
    replay: 'safe',
    execute: async () =>
      jsonOut(opts.listWatches ? opts.listWatches() : { watches: [], wakeups: [] }, true),
  })

  const scheduleWakeupTool = defineTool({
    name: 'schedule_wakeup',
    description:
      opts.descriptions?.scheduleWakeup ??
      'Schedule a one-shot delayed self-wakeup (anti-loop capped at 5 consecutive auto-wakeups).',
    parameters: obj({
      key: str(),
      about: str(),
      afterSeconds: opt(num()),
      at: opt(str({ description: 'ISO 8601 timestamp' })),
    }),
    replay: 'safe',
    execute: async (args) =>
      jsonOut(
        opts.scheduleWakeup
          ? opts.scheduleWakeup(args)
          : { ok: false, error: 'schedule_wakeup unavailable' },
      ),
  })

  const cancelWakeupTool = defineTool({
    name: 'cancel_wakeup',
    description: opts.descriptions?.cancelWakeup ?? 'Cancel a pending scheduled wakeup by key.',
    parameters: obj({ key: str() }),
    replay: 'safe',
    execute: async (args) =>
      jsonOut(
        opts.cancelWakeup
          ? opts.cancelWakeup(args)
          : { ok: false, error: 'cancel_wakeup unavailable' },
      ),
  })

  return [
    watchExternalTool,
    unwatchExternalTool,
    listWatchesTool,
    scheduleWakeupTool,
    cancelWakeupTool,
  ]
}
