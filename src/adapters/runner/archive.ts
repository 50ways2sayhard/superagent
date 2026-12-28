// Per-Assignment run archive (§17.3): <workRoot>/.runs/<assignment>/. Writing it must never
// break the run, so every write swallows its own errors.
import { createWriteStream, type WriteStream } from 'node:fs'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import type { ContextItem, RunSummary } from '../../protocol/assignment.ts'
import type { RunArchive } from './agents/adapter.ts'

export class RunArchiveWriter implements RunArchive {
  dir: string
  agent: string
  exitCodes: (number | null)[] = []
  repairs = 0
  private wroteInvocation = false
  private closed = false
  private streamLog?: WriteStream
  private stderrLog?: WriteStream
  private streamLogFailed = false
  private stderrLogFailed = false
  private pending = new Set<Promise<void>>()

  constructor(workRoot: string, assignmentId: string, agent: string) {
    this.dir = join(workRoot, '.runs', assignmentId)
    this.agent = agent
  }

  async init(): Promise<void> {
    await mkdir(this.dir, { recursive: true })
  }

  get contextFile(): string {
    return join(this.dir, 'context.json')
  }

  async writeContext(items: ContextItem[]): Promise<void> {
    // The agent reads this file, so unlike the rest it must exist.
    await writeFile(this.contextFile, JSON.stringify({ items }, null, 2))
  }

  process(info: { purpose: 'work' | 'repair'; argv: string[]; cwd: string; envNames: string[] }) {
    if (info.purpose === 'repair') this.repairs++
    if (!this.wroteInvocation) {
      this.wroteInvocation = true
      const p = this.safeAsync(() =>
        writeFile(
          join(this.dir, 'invocation.json'),
          JSON.stringify({ agent: this.agent, ...info }, null, 2),
        ),
      )
      this.pending.add(p)
      void p.finally(() => this.pending.delete(p))
    }
    this.writeStreamLine(
      JSON.stringify({ type: 'superagent.turn', purpose: info.purpose, at: Date.now() }),
    )
  }

  stdout(line: string) {
    this.writeStreamLine(line)
  }

  stderr(chunk: string) {
    const ws = this.getStream('stderr')
    if (!ws) return
    try {
      ws.write(chunk)
    } catch (e) {
      this.logError(e)
    }
  }

  exit(code: number | null) {
    this.exitCodes.push(code)
  }

  async writeSummary(summary: RunSummary): Promise<void> {
    await this.safeAsync(() =>
      writeFile(join(this.dir, 'summary.json'), JSON.stringify(summary, null, 2)),
    )
  }

  async close(): Promise<void> {
    this.closed = true
    const streamLog = this.streamLog
    const stderrLog = this.stderrLog
    this.streamLog = undefined
    this.stderrLog = undefined
    await Promise.all([this.closeStream(streamLog), this.closeStream(stderrLog), ...this.pending])
  }

  private writeStreamLine(line: string) {
    const ws = this.getStream('stream')
    if (!ws) return
    try {
      ws.write(line + '\n')
    } catch (e) {
      this.logError(e)
    }
  }

  private getStream(kind: 'stream' | 'stderr'): WriteStream | undefined {
    if (this.closed) return undefined
    if (kind === 'stream') {
      if (this.streamLogFailed) return undefined
      if (!this.streamLog) this.streamLog = this.openStream('stream', 'stream.jsonl')
      const ws = this.streamLog
      return ws && !ws.destroyed && !ws.writableEnded ? ws : undefined
    }
    if (this.stderrLogFailed) return undefined
    if (!this.stderrLog) this.stderrLog = this.openStream('stderr', 'stderr.log')
    const ws = this.stderrLog
    return ws && !ws.destroyed && !ws.writableEnded ? ws : undefined
  }

  private openStream(kind: 'stream' | 'stderr', file: string): WriteStream | undefined {
    try {
      const ws = createWriteStream(join(this.dir, file), { flags: 'a' })
      ws.on('error', (err) => {
        this.logError(err)
        if (kind === 'stream') {
          this.streamLogFailed = true
          if (this.streamLog === ws) this.streamLog = undefined
        } else {
          this.stderrLogFailed = true
          if (this.stderrLog === ws) this.stderrLog = undefined
        }
      })
      return ws
    } catch (e) {
      this.logError(e)
      if (kind === 'stream') this.streamLogFailed = true
      else this.stderrLogFailed = true
      return undefined
    }
  }

  private closeStream(ws: WriteStream | undefined): Promise<void> {
    if (!ws || ws.closed || ws.destroyed) return Promise.resolve()
    return new Promise<void>((resolve) => {
      let settled = false
      const done = () => {
        if (settled) return
        settled = true
        ws.off('close', done)
        ws.off('error', done)
        resolve()
      }
      ws.once('close', done)
      ws.once('error', done)
      try {
        ws.end()
      } catch (e) {
        this.logError(e)
        done()
      }
    })
  }

  private async safeAsync(fn: () => Promise<void>): Promise<void> {
    try {
      await fn()
    } catch (e) {
      this.logError(e)
    }
  }

  private logError(e: unknown) {
    console.error(`run archive ${this.dir}: ${(e as Error).message}`)
  }
}
