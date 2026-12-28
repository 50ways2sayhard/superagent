import type { Db } from '../store/db.ts'

export function recordCronJobIfUnseen(db: Db, job: string, now: number): boolean {
  return (
    db.prepare('INSERT OR IGNORE INTO cron_job (job, since) VALUES (?, ?)').run(job, now).changes >
    0
  )
}

export function getCronJobSince(db: Db, job: string): number | undefined {
  const row = db.prepare('SELECT since FROM cron_job WHERE job = ?').get(job) as
    | { since: number }
    | undefined
  return row?.since
}
