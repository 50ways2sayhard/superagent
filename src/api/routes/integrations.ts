// External Integrations (MCP / Webhook), External Watches, Scheduled Wakeups,
// and universal SessionNotice API routes. Zero direct SQLite / repository imports.
import { validateIntegrationConfig } from '../../config/integrations.ts'
import { parseMcpJsonImport } from '../../config/mcp-json-import.ts'
import type {
  IntegrationAuthMode,
  IntegrationConfig,
  McpJsonImportConflictMode,
  McpJsonImportEntryView,
  PluginInstallMode,
  SessionTarget,
} from '../../domain/integration.ts'
import { fail, requireNonEmpty, type RouteDef } from './types.ts'

const VALID_AUTH_MODES = new Set<IntegrationAuthMode>([
  'browser_redirect',
  'device_code',
  'external_cli',
])

function parseTarget(raw: unknown): SessionTarget | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null
  const r = raw as Record<string, unknown>
  if (r.kind === 'main') return { kind: 'main' }
  if (r.kind === 'plan') {
    const planId = Number(r.planId)
    return Number.isInteger(planId) && planId > 0 ? { kind: 'plan', planId } : null
  }
  if (r.kind === 'ticket') {
    const ticketId = requireNonEmpty(r.ticketId)
    return ticketId ? { kind: 'ticket', ticketId } : null
  }
  return null
}

export const integrationRoutes: Record<string, RouteDef> = {
  integrations: {
    run: async (d) => ({
      integrations: d.listIntegrations?.() ?? [],
      drivers: d.integrationDrivers?.() ?? [],
      plugins: (await d.installedPlugins?.()) ?? [],
      configurable: Boolean(d.saveIntegration),
    }),
  },
  'plugins/preview': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.previewPluginInstall) return fail(501, 'plugin management is not enabled on this hub')
      const source = requireNonEmpty(b?.source)
      if (!source) return fail(400, 'source is required')
      const mode: PluginInstallMode | undefined =
        b?.mode === 'link' ? 'link' : b?.mode === 'managed' ? 'managed' : undefined
      const ref = requireNonEmpty(b?.ref)
      try {
        return await d.previewPluginInstall({ source, mode, ref })
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  'plugins/install': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.installPlugin) return fail(501, 'plugin management is not enabled on this hub')
      const source = requireNonEmpty(b?.source)
      if (!source) return fail(400, 'source is required')
      const mode: PluginInstallMode | undefined =
        b?.mode === 'link' ? 'link' : b?.mode === 'managed' ? 'managed' : undefined
      const ref = requireNonEmpty(b?.ref)
      try {
        const res = await d.installPlugin({
          source,
          mode,
          ref,
          force: b?.force === true,
          runPrerequisites: b?.runPrerequisites === true,
          runSetup: b?.runSetup !== false,
          skipSelfCheck: b?.skipSelfCheck === true,
        })
        if (!res.ok) return fail(400, res.error ?? 'plugin install failed', { result: res })
        return { ...res, plugins: (await d.installedPlugins?.()) ?? [] }
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  'plugins/setup': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.runPluginSetup) return fail(501, 'plugin management is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      if (!id) return fail(400, 'id is required')
      try {
        const res = await d.runPluginSetup({
          id,
          runPrerequisites: b?.runPrerequisites === true,
          runSetup: b?.runSetup !== false,
          skipSelfCheck: b?.skipSelfCheck === true,
        })
        if (!res.ok) return fail(400, res.error ?? 'plugin setup failed', { result: res })
        return { ...res, plugins: (await d.installedPlugins?.()) ?? [] }
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  'plugins/update': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.updatePlugin) return fail(501, 'plugin management is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      if (!id) return fail(400, 'id is required')
      const source = requireNonEmpty(b?.source)
      const ref = requireNonEmpty(b?.ref)
      try {
        const res = await d.updatePlugin({
          id,
          source,
          ref,
          runPrerequisites: b?.runPrerequisites === true,
          runSetup: b?.runSetup !== false,
          skipSelfCheck: b?.skipSelfCheck === true,
        })
        if (!res.ok) return fail(400, res.error ?? 'plugin update failed', { result: res })
        return { ...res, plugins: (await d.installedPlugins?.()) ?? [] }
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  'plugins/remove': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.removePlugin) return fail(501, 'plugin management is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      if (!id) return fail(400, 'id is required')
      const res = await d.removePlugin({ id, force: b?.force === true })
      if (!res.ok) {
        return fail(
          res.status ?? 400,
          res.error ?? 'plugin remove failed',
          res.activeIntegrations ? { activeIntegrations: res.activeIntegrations } : undefined,
        )
      }
      return { ...res, plugins: (await d.installedPlugins?.()) ?? [] }
    },
  },
  'plugins/reload': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.reloadPlugin) return fail(501, 'plugin management is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      if (!id) return fail(400, 'id is required')
      try {
        const res = await d.reloadPlugin(id)
        return { ...res, plugins: (await d.installedPlugins?.()) ?? [] }
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  'plugins/logs': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.readPluginInstallLog) return fail(501, 'plugin management is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      if (!id) return fail(400, 'id is required')
      const tailBytes =
        typeof b?.tailBytes === 'number' && Number.isFinite(b.tailBytes)
          ? Math.floor(b.tailBytes)
          : undefined
      const res = await d.readPluginInstallLog(id, { tailBytes })
      if (!res.ok) return fail(res.status ?? 404, res.error ?? 'plugin logs unavailable')
      return res
    },
  },
  'integrations/save': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.saveIntegration) return fail(501, 'integrations editing is not enabled on this hub')
      const raw = (
        b?.integration && typeof b.integration === 'object' ? b.integration : b
      ) as Record<string, unknown>
      const renameFrom = requireNonEmpty(b?.renameFrom)
      const clearSecrets = Array.isArray(b?.clearSecrets)
        ? b.clearSecrets.map((s: unknown) => String(s))
        : undefined
      let cfg: IntegrationConfig
      try {
        cfg = validateIntegrationConfig(raw)
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
      try {
        const saved = await d.saveIntegration(user.login, cfg, { renameFrom, clearSecrets })
        return { integration: saved, integrations: d.listIntegrations?.() ?? [] }
      } catch (e) {
        return fail(400, e instanceof Error ? e.message : String(e))
      }
    },
  },
  'integrations/import-json': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.saveIntegration) return fail(501, 'integrations editing is not enabled on this hub')
      const rawConflictMode =
        b?.conflictMode === undefined || b?.conflictMode === null || b?.conflictMode === ''
          ? 'skip'
          : b.conflictMode
      if (rawConflictMode !== 'skip' && rawConflictMode !== 'overwrite') {
        return fail(400, 'conflictMode must be "skip" or "overwrite"')
      }
      const conflictMode: McpJsonImportConflictMode = rawConflictMode
      if (b?.dryRun !== undefined && typeof b.dryRun !== 'boolean') {
        return fail(400, 'dryRun must be a boolean')
      }
      const dryRun = b?.dryRun === true
      let selectedIds: Set<string> | undefined
      if (b?.selectedIds !== undefined && b?.selectedIds !== null) {
        if (
          !Array.isArray(b.selectedIds) ||
          !b.selectedIds.every((id: unknown) => typeof id === 'string')
        ) {
          return fail(400, 'selectedIds must be an array of strings')
        }
        selectedIds = new Set(
          b.selectedIds.map((id: string) => id.trim().toLowerCase()).filter(Boolean),
        )
      }

      const batch = parseMcpJsonImport(
        { json: b?.json, mcpServers: b?.mcpServers, servers: b?.servers },
        d.listIntegrations?.() ?? [],
        conflictMode,
      )
      if (!batch.ok) {
        return fail(400, batch.error ?? 'invalid MCP JSON payload')
      }

      if (selectedIds) {
        let toCreate = 0
        let toOverwrite = 0
        let toSkip = 0
        for (const entry of batch.entries) {
          if (entry.view.action === 'error') continue
          if (!selectedIds.has(entry.view.id)) {
            entry.view = { ...entry.view, action: 'skip' }
          }
          if (entry.view.action === 'create') toCreate++
          else if (entry.view.action === 'overwrite') toOverwrite++
          else if (entry.view.action === 'skip') toSkip++
        }
        batch.summary.toCreate = toCreate
        batch.summary.toOverwrite = toOverwrite
        batch.summary.toSkip = toSkip
      }

      if (dryRun) {
        return {
          ok: true,
          dryRun: true,
          conflictMode,
          valid: batch.valid,
          summary: batch.summary,
          entries: batch.entries.map((e) => e.view),
        }
      }

      if (!batch.valid) {
        return fail(400, 'import batch contains invalid MCP server entries', {
          dryRun: false,
          conflictMode,
          valid: false,
          summary: batch.summary,
          entries: batch.entries.map((e) => e.view),
        })
      }

      const summary = { ...batch.summary }
      const resultEntries: McpJsonImportEntryView[] = []
      const entriesToSave = batch.entries.filter((e) => e.view.action !== 'skip' && e.config)

      if (entriesToSave.length > 0 && d.saveIntegrationsBatch) {
        try {
          await d.saveIntegrationsBatch(
            user.login,
            entriesToSave.map((e) => e.config!),
            { replaceSecrets: true },
          )
          for (const entry of batch.entries) {
            if (entry.view.action === 'skip' || !entry.config) {
              summary.skipped++
              resultEntries.push({ ...entry.view, status: 'skipped' })
            } else if (entry.view.action === 'overwrite') {
              summary.overwritten++
              resultEntries.push({ ...entry.view, status: 'overwritten' })
            } else {
              summary.imported++
              resultEntries.push({ ...entry.view, status: 'imported' })
            }
          }
        } catch (e) {
          const errMsg = e instanceof Error ? e.message : String(e)
          for (const entry of batch.entries) {
            if (entry.view.action === 'skip' || !entry.config) {
              summary.skipped++
              resultEntries.push({ ...entry.view, status: 'skipped' })
            } else {
              summary.failed++
              resultEntries.push({ ...entry.view, status: 'error', error: errMsg })
            }
          }
        }
      } else {
        for (const entry of batch.entries) {
          if (entry.view.action === 'skip' || !entry.config) {
            summary.skipped++
            resultEntries.push({ ...entry.view, status: 'skipped' })
            continue
          }
          try {
            await d.saveIntegration(user.login, entry.config, { replaceSecrets: true })
            if (entry.view.action === 'overwrite') {
              summary.overwritten++
              resultEntries.push({ ...entry.view, status: 'overwritten' })
            } else {
              summary.imported++
              resultEntries.push({ ...entry.view, status: 'imported' })
            }
          } catch (e) {
            summary.failed++
            resultEntries.push({
              ...entry.view,
              status: 'error',
              error: e instanceof Error ? e.message : String(e),
            })
          }
        }
      }

      return {
        ok: summary.failed === 0,
        dryRun: false,
        conflictMode,
        valid: true,
        summary,
        entries: resultEntries,
        integrations: d.listIntegrations?.() ?? [],
      }
    },
  },
  'integrations/delete': {
    admin: true,
    run: async (d, user, b) => {
      if (!d.deleteIntegration) return fail(501, 'integrations editing is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      if (!id) return fail(400, 'id is required')
      const res = await d.deleteIntegration(user.login, id, { force: b?.force === true })
      if (!res.ok)
        return fail(
          res.status,
          res.error,
          res.activeWatches ? { activeWatches: res.activeWatches } : undefined,
        )
      return { ok: true, deleted: id, integrations: d.listIntegrations?.() ?? [] }
    },
  },
  'integrations/test': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.testIntegration) return fail(501, 'integrations testing is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      const clearSecrets = Array.isArray(b?.clearSecrets)
        ? b.clearSecrets.map((s: unknown) => String(s))
        : undefined
      let config: IntegrationConfig | undefined
      if (b?.integration && typeof b.integration === 'object') {
        try {
          config = validateIntegrationConfig(b.integration)
        } catch (e) {
          return fail(400, e instanceof Error ? e.message : String(e))
        }
      }
      if (!id && !config) return fail(400, 'id or integration config is required')
      return d.testIntegration({ id, config, clearSecrets })
    },
  },
  'integrations/sync': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.syncIntegrations) return fail(501, 'integrations sync is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      return d.syncIntegrations(id)
    },
  },
  'integrations/auth/begin': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.beginIntegrationAuth) return fail(501, 'integration auth is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      if (!id) return fail(400, 'id is required')
      const rawMode = requireNonEmpty(b?.mode)
      let mode: IntegrationAuthMode | undefined
      if (rawMode) {
        if (!VALID_AUTH_MODES.has(rawMode as IntegrationAuthMode)) {
          return fail(400, `unsupported auth mode "${rawMode}"`)
        }
        mode = rawMode as IntegrationAuthMode
      }
      const res = await d.beginIntegrationAuth({ id, mode })
      if (!res.ok) return fail(res.status ?? 400, res.error ?? 'failed to begin auth')
      return res
    },
  },
  'integrations/auth/poll': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.pollIntegrationAuth) return fail(501, 'integration auth is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      const sessionId = requireNonEmpty(b?.sessionId)
      if (!id || !sessionId) return fail(400, 'id and sessionId are required')
      const res = await d.pollIntegrationAuth({ id, sessionId })
      if (res.httpStatus && res.httpStatus >= 400) {
        return fail(res.httpStatus, res.error ?? 'failed to poll auth')
      }
      return res
    },
  },
  'integrations/auth/complete': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.completeIntegrationAuth)
        return fail(501, 'integration auth is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      const sessionId = requireNonEmpty(b?.sessionId)
      if (!id || !sessionId) return fail(400, 'id and sessionId are required')
      const params: Record<string, string> | undefined =
        b?.params && typeof b.params === 'object' && !Array.isArray(b.params)
          ? Object.fromEntries(
              Object.entries(b.params as Record<string, unknown>)
                .filter(([, v]) => typeof v === 'string')
                .map(([k, v]) => [k, v as string]),
            )
          : undefined
      const res = await d.completeIntegrationAuth({
        id,
        sessionId,
        code: requireNonEmpty(b?.code),
        state: requireNonEmpty(b?.state),
        error: requireNonEmpty(b?.error),
        errorDescription: requireNonEmpty(b?.errorDescription),
        params,
      })
      if (!res.ok) return fail(res.status ?? 400, res.error ?? 'failed to complete auth')
      return res
    },
  },
  'integrations/auth/logout': {
    admin: true,
    run: async (d, _u, b) => {
      if (!d.logoutIntegrationAuth) return fail(501, 'integration auth is not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      if (!id) return fail(400, 'id is required')
      const res = await d.logoutIntegrationAuth(id)
      if (!res.ok) return fail(res.status ?? 400, res.error ?? 'failed to logout auth')
      return res
    },
  },
  watches: {
    run: async (d, user, b) => {
      const planIdRaw =
        b?.planId !== undefined && b?.planId !== null && b?.planId !== ''
          ? Number(b.planId)
          : undefined
      const integrationId = requireNonEmpty(b?.integrationId)
      const out = d.listWatches?.({
        ...(typeof planIdRaw === 'number' && Number.isInteger(planIdRaw) && planIdRaw > 0
          ? { planId: planIdRaw }
          : {}),
        ...(integrationId ? { integrationId } : {}),
        by: user,
      }) ?? { watches: [], wakeups: [] }
      return out
    },
  },
  'watches/cancel': {
    run: async (d, user, b) => {
      if (!d.cancelWatch) return fail(501, 'watches are not enabled on this hub')
      const id = requireNonEmpty(b?.id)
      const kind = b?.kind === 'wakeup' ? 'wakeup' : 'watch'
      if (!id) return fail(400, 'id is required')
      const res = d.cancelWatch(kind, id, user)
      return res.ok ? { ok: true, cancelled: res.cancelled } : fail(res.status, res.error)
    },
  },
  'sessions/notify': {
    run: async (d, user, b) => {
      if (!d.notifySession) return fail(501, 'session notifications are not enabled on this hub')
      const target = parseTarget(b?.target)
      if (!target)
        return fail(
          400,
          'valid target ({ kind: "main" | "plan" | "ticket", planId?, ticketId? }) is required',
        )
      if (target.kind === 'main') {
        if (!user.admin) return fail(403, 'admin only')
      } else if (target.kind === 'ticket') {
        if (!d.queries.ticketExists(target.ticketId)) return fail(404, 'no such ticket')
        if (!user.admin) {
          const owner = d.queries.getTicketPlacement(target.ticketId)?.initiator
          if (!owner || owner !== user.login) return fail(403, 'forbidden')
        }
      } else if (target.kind === 'plan') {
        if (!user.admin) {
          const owner = d.planInitiator?.(target.planId)
          if (!owner || owner !== user.login) return fail(403, 'forbidden')
        }
      }
      const topic = requireNonEmpty(b?.topic) ?? 'external'
      const title = requireNonEmpty(b?.title) ?? 'External Notification'
      const body = requireNonEmpty(b?.body) ?? requireNonEmpty(b?.text)
      if (!body) return fail(400, 'body is required')
      const res = d.notifySession({
        target,
        topic,
        title,
        body,
        sender: user.login,
        sourceKind: 'external_api',
        dedupeKey: requireNonEmpty(b?.dedupeKey),
      })
      return res.ok
        ? { ok: true, noticeId: res.noticeId, ...(res.deduped ? { deduped: true } : {}) }
        : fail(res.status, res.error)
    },
  },
}
