// Hub process entrypoint (`npm start`): reads hub.yaml (SA_HUB_CONFIG, default
// ~/.superagent/hub.yaml) with SA_* environment overrides. `superagent serve` does the same.
import { join } from 'node:path'
import { homedir } from 'node:os'
import { loadHubConfig } from '../config/hub.ts'
import { serve } from './serve.ts'

process.removeAllListeners('warning')
process.on('warning', (w) => {
  if (w.name === 'ExperimentalWarning' && /SQLite/.test(w.message)) return
  console.error(`${w.name}: ${w.message}`)
})

const configPath = process.env.SA_HUB_CONFIG ?? join(homedir(), '.superagent', 'hub.yaml')
const served = await serve(loadHubConfig(configPath, process.env, { requireFile: true }))

for (const sig of ['SIGINT', 'SIGTERM'] as const) {
  process.on(sig, async () => {
    console.error('shutting down...')
    await served.close()
    process.exit(0)
  })
}
