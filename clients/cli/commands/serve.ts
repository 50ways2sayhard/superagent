// `superagent serve`: run the Hub on this machine from <dir>/hub.yaml. The one `superagent` command that is not a
// client of the API — it is the server.
import { join } from 'node:path'
import { expandHome } from '../../../src/adapters/runner/runtime.ts'
import { loadHubConfig } from '../../../src/config/hub.ts'
import { serve as start } from '../../../src/server/serve.ts'
export {
  createOfflineDebugClient,
  resolveOfflineDbPath,
  type OfflineDebugClient,
  type OfflineDebugOptions,
} from '../../../src/server/offline-debug.ts'
import { UsageError } from '../client.ts'
import type { Opts } from '../options.ts'

export async function serve(o: Opts): Promise<number> {
  const configPath = o.dir
    ? join(expandHome(o.dir), 'hub.yaml')
    : (process.env.SA_HUB_CONFIG ?? join(expandHome('~/.superagent'), 'hub.yaml'))
  const cfg = loadHubConfig(configPath, process.env, { requireFile: true })
  if (o.port !== undefined) {
    const port = Number(o.port)
    if (!Number.isInteger(port) || port < 1 || port > 65535) {
      throw new UsageError(`invalid --port ${o.port} (must be 1-65535)`)
    }
    const oldPort = cfg.port
    cfg.port = port
    if (cfg.publicUrl === `http://localhost:${oldPort}`) {
      cfg.publicUrl = `http://localhost:${port}`
    }
  }
  const served = await start(cfg)
  await new Promise<void>((done) => {
    for (const sig of ['SIGINT', 'SIGTERM'] as const) {
      process.once(sig, () => {
        console.error('shutting down...')
        void served.close().then(done)
      })
    }
  })
  return 0
}
