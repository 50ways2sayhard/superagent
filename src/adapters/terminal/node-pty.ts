// Real `PtyProvider` backed by the optional `node-pty` native dependency.
// Loaded dynamically so hubs running without the native module (or on hosts
// where prebuilds are unavailable) degrade to `available: false` instead of
// crashing at startup.
import type { PtyProcess, PtyProvider, PtySpawnOptions } from './types.ts'

interface NodePtyModule {
  spawn(
    file: string,
    args: string[],
    options: {
      name?: string
      cols?: number
      rows?: number
      cwd?: string
      env?: Record<string, string>
    },
  ): {
    pid: number
    write(data: string): void
    resize(cols: number, rows: number): void
    kill(signal?: string): void
    onData(cb: (data: string) => void): void
    onExit(cb: (e: { exitCode: number; signal?: number }) => void): void
  }
}

const unavailable: PtyProvider = {
  available: false,
  spawn() {
    throw new Error('node-pty unavailable')
  },
}

export async function loadNodePtyProvider(): Promise<PtyProvider> {
  let mod: NodePtyModule
  try {
    const imported = (await import('node-pty')) as unknown as NodePtyModule & {
      default?: NodePtyModule
    }
    mod = (imported.default ?? imported) as NodePtyModule
    if (typeof mod.spawn !== 'function') return unavailable
  } catch {
    return unavailable
  }

  const encoder = new TextEncoder()
  return {
    available: true,
    spawn(options: PtySpawnOptions): PtyProcess {
      const proc = mod.spawn(options.shell, options.args, {
        name: 'xterm-256color',
        cols: options.cols,
        rows: options.rows,
        cwd: options.cwd,
        env: options.env,
      })
      const dataCbs: ((data: Uint8Array) => void)[] = []
      const exitCbs: ((e: { exitCode: number; signal?: number }) => void)[] = []
      // Streaming decoder so multi-byte UTF-8 (e.g. CJK input) split across
      // binary WS frames is never corrupted mid-codepoint.
      const decoder = new TextDecoder('utf-8', { fatal: false })
      proc.onData((chunk) => {
        const bytes = encoder.encode(chunk)
        for (const cb of dataCbs) cb(bytes)
      })
      proc.onExit((e) => {
        for (const cb of exitCbs) cb(e)
      })
      return {
        pid: proc.pid,
        write(data) {
          if (typeof data === 'string') {
            proc.write(data)
          } else {
            proc.write(decoder.decode(data, { stream: true }))
          }
        },
        resize(cols, rows) {
          proc.resize(cols, rows)
        },
        kill(signal) {
          proc.kill(signal)
        },
        onData(cb) {
          dataCbs.push(cb)
        },
        onExit(cb) {
          exitCbs.push(cb)
        },
      }
    },
  }
}
