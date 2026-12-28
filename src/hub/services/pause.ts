// Pause switch (§12): while paused the Hub stops acting — no Eval, launches, retries, dispatch to
// Nodes, or messages out — but Sources keep recording, so nothing that arrives is lost. Cancels
// still run, so a person can stop work while paused. Resume picks everything up where it was.
import { journal } from '../store/journal.ts'
import { deleteState, getStateJson, setStateJson } from '../repos/kv.ts'
import { tx, type Db } from '../store/db.ts'

export interface Paused {
  by: string
  reason?: string
  at: number
}

export function paused(db: Db): Paused | null {
  return getStateJson<Paused>(db, 'paused') ?? null
}

export function setPaused(
  c: { db: Db; now: () => number; log?: (e: Record<string, unknown>) => void },
  by: string,
  pause: boolean,
  reason?: string,
) {
  tx(c.db, () => {
    if (pause) {
      const p: Paused = { by, at: c.now(), ...(reason ? { reason } : {}) }
      setStateJson(c.db, 'paused', p)
      journal(c, 'hub.paused', {}, { by })
    } else if (deleteState(c.db, 'paused')) {
      journal(c, 'hub.resumed', {}, { by })
    }
  })
}
