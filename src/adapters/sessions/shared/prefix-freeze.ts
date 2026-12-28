// Compaction-window prefix-cache freezer for pi-durable sessions.
// Keeps dynamic system sections (e.g. `adaptive_memories`, `codemode` tool catalog) byte-identical
// within a single compaction window (`headId` with an existing `pi.system` entry) so serving
// prefix caches stay warm; mid-window changes are appended as durable trailing `sa.prefix_delta`
// user entries and folded cleanly into the next fresh `pi.system` baseline after compaction.
import { createHash } from 'node:crypto'
import type { Context } from '@earendil-works/chord/context'
import type {
  Conversation,
  EntryId,
  Extension,
  PromptSection,
  ToolRegistration,
} from '@earendil-works/pi-durable'

export interface PrefixDeltaProbe {
  key: string
  label: string
  /** Set false when `readLive()` summarizes state in a different format from the raw system section (e.g. MCP codemode). */
  compareToRawSection?: boolean
  readLive(): string | undefined
}

export interface PrefixSyncResult {
  headId: EntryId | null
  hasSystemInWindow: boolean
  emittedKeys: string[]
}

export function unwrapTaggedSection(key: string, shownValue: string, tag = true): string {
  if (!tag) return shownValue
  const openTag = `<${key}>\n`
  const closeTag = `\n</${key}>`
  if (shownValue.startsWith(openTag) && shownValue.endsWith(closeTag)) {
    return shownValue.slice(openTag.length, shownValue.length - closeTag.length)
  }
  return shownValue
}

function replayShownSections(messages: readonly unknown[]): Map<string, string> {
  const shown = new Map<string, string>()
  for (const msg of messages) {
    if (!msg || typeof msg !== 'object') continue
    const rec = msg as { role?: unknown; sections?: Record<string, unknown> }
    if (rec.role !== 'system' || !rec.sections || typeof rec.sections !== 'object') continue
    for (const [key, value] of Object.entries(rec.sections)) {
      if (value === null) {
        shown.delete(key)
      } else if (typeof value === 'string') {
        shown.set(key, value)
      }
    }
  }
  return shown
}

export class PrefixWindowFreezer {
  private frozenInWindow = false
  private baselineRenderedKeys = new Set<string>()
  private sectionTagByKey = new Map<string, boolean>()

  wrapSection<T extends ToolRegistration>(sec: PromptSection<T>): PromptSection<T> {
    const tag = sec.tag !== false
    this.sectionTagByKey.set(sec.key, tag)
    return {
      ...sec,
      render: async (input, context) => {
        if (this.frozenInWindow || this.baselineRenderedKeys.has(sec.key)) {
          if (Object.hasOwn(input.shown, sec.key)) {
            return unwrapTaggedSection(sec.key, input.shown[sec.key]!, tag)
          }
          // Keep absent for the remainder of this window so adding a section mid-window
          // never mutates the cached system prefix.
          return undefined
        }
        const value = await sec.render(input, context)
        this.baselineRenderedKeys.add(sec.key)
        return value
      },
    }
  }

  wrapExtensionSections<T extends ToolRegistration>(
    ext: Extension<T>,
    keys?: ReadonlySet<string>,
  ): Extension<T> {
    if (!ext.sections?.length) return ext
    return {
      ...ext,
      sections: ext.sections.map((s) => (!keys || keys.has(s.key) ? this.wrapSection(s) : s)),
    }
  }

  async syncBeforeTurn(
    root: Conversation,
    probes: readonly PrefixDeltaProbe[],
    ctx: Context,
  ): Promise<PrefixSyncResult> {
    const view = await root.context(ctx)
    const headId = view.head?.id ?? null
    // Mirrors pi-durable's `planSystemEntries` exact window-baseline rule:
    // a new baseline is only written when there is no `pi.system` entry after `headId`.
    const hasSystemInWindow = view.entries.some(
      (e) => e.kind === 'pi.system' && (headId === null || e.id > headId),
    )
    this.frozenInWindow = hasSystemInWindow
    if (!hasSystemInWindow) {
      this.baselineRenderedKeys.clear()
      const baselineRecorded = new Map<string, string>()
      for (const e of view.entries) {
        if (e.kind !== 'sa.prefix_baseline') continue
        if (headId !== null && e.id <= headId) continue
        const data = e.data as { key?: unknown; content?: unknown } | undefined
        if (data && typeof data.key === 'string' && typeof data.content === 'string') {
          baselineRecorded.set(data.key, data.content)
        }
      }
      for (const probe of probes) {
        if (probe.compareToRawSection !== false) continue
        const live = probe.readLive()?.trim() ?? ''
        if (baselineRecorded.get(probe.key) === live) continue
        const hash = createHash('sha256').update(live).digest('hex').slice(0, 16)
        await root.submit(
          {
            type: 'write',
            requestId: `prefix_baseline:${headId ?? 'init'}:${probe.key}:${hash}`,
            entry: {
              kind: 'sa.prefix_baseline',
              data: { headId, key: probe.key, hash, content: live },
            },
          },
          ctx,
        )
      }
      return { headId, hasSystemInWindow: false, emittedKeys: [] }
    }

    const shownRaw = replayShownSections(view.messages)
    const lastDeliveredByKey = new Map<string, string>()
    for (const [key, rawValue] of shownRaw) {
      const tag = this.sectionTagByKey.get(key) ?? true
      lastDeliveredByKey.set(key, unwrapTaggedSection(key, rawValue, tag))
    }

    for (const e of view.entries) {
      if (e.kind !== 'sa.prefix_baseline') continue
      if (headId !== null && e.id <= headId) continue
      const data = e.data as { key?: unknown; content?: unknown } | undefined
      if (data && typeof data.key === 'string' && typeof data.content === 'string') {
        lastDeliveredByKey.set(data.key, data.content)
      }
    }

    for (const e of view.entries) {
      if (e.kind !== 'sa.prefix_delta') continue
      if (headId !== null && e.id <= headId) continue
      const data = e.data as { key?: unknown; content?: unknown } | undefined
      if (data && typeof data.key === 'string' && typeof data.content === 'string') {
        lastDeliveredByKey.set(data.key, data.content)
      }
    }

    const nonRawKeys = new Set(
      probes.filter((p) => p.compareToRawSection === false).map((p) => p.key),
    )
    const hasRecordedNonRaw = new Set<string>()
    for (const e of view.entries) {
      if (e.kind !== 'sa.prefix_baseline' && e.kind !== 'sa.prefix_delta') continue
      if (headId !== null && e.id <= headId) continue
      const data = e.data as { key?: unknown } | undefined
      if (data && typeof data.key === 'string') hasRecordedNonRaw.add(data.key)
    }

    const emittedKeys: string[] = []
    for (const probe of probes) {
      const live = probe.readLive()?.trim() ?? ''
      if (nonRawKeys.has(probe.key) && !hasRecordedNonRaw.has(probe.key)) {
        const hash = createHash('sha256').update(live).digest('hex').slice(0, 16)
        await root.submit(
          {
            type: 'write',
            requestId: `prefix_baseline:${headId ?? 'init'}:${probe.key}:${hash}`,
            entry: {
              kind: 'sa.prefix_baseline',
              data: { headId, key: probe.key, hash, content: live },
            },
          },
          ctx,
        )
        continue
      }
      const prev = (lastDeliveredByKey.get(probe.key) ?? '').trim()
      if (live === prev) continue
      const hash = createHash('sha256').update(live).digest('hex').slice(0, 16)
      const text = live
        ? `[Prefix Delta · ${probe.label}]\nThe following ${probe.label} changed during this window (system prefix stays cached; treat this update as authoritative):\n${live}`
        : `[Prefix Delta · ${probe.label}]\nAll ${probe.label} entries were cleared during this window; ignore earlier ${probe.label} entries from the cached prefix.`
      await root.submit(
        {
          type: 'write',
          requestId: `prefix_delta:${headId ?? 'init'}:${probe.key}:${hash}`,
          entry: {
            kind: 'sa.prefix_delta',
            data: { headId, key: probe.key, hash, content: live },
            model: [{ role: 'user', content: [{ type: 'text', text }], timestamp: Date.now() }],
          },
        },
        ctx,
      )
      emittedKeys.push(probe.key)
    }

    return { headId, hasSystemInWindow: true, emittedKeys }
  }
}
