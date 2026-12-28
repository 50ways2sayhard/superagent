// PTY abstraction for the hub terminal service. `node-pty` is an optional
// dependency, so everything talks to the `PtyProvider` port and tests inject
// fakes; the real adapter lives in `node-pty.ts`.
export interface PtyProcess {
  readonly pid: number
  write(data: string | Uint8Array): void
  resize(cols: number, rows: number): void
  kill(signal?: string): void
  onData(cb: (data: Uint8Array) => void): void
  onExit(cb: (e: { exitCode: number; signal?: number }) => void): void
}

export interface PtySpawnOptions {
  shell: string
  args: string[]
  cwd: string
  cols: number
  rows: number
  env: Record<string, string>
}

export interface PtyProvider {
  readonly available: boolean
  spawn(options: PtySpawnOptions): PtyProcess
}

export interface TerminalSessionSummary {
  sessionId: string
  pid: number
  shell: string
  cwd: string
  cols: number
  rows: number
  attached: boolean
  exited: boolean
  exitCode: number | null
}
