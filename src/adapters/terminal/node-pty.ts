// Real `PtyProvider` backed by the optional `node-pty` native dependency.
// Loaded dynamically so hubs running without the native module (or on hosts
// where prebuilds are unavailable) degrade to `available: false` instead of
// crashing at startup.
import { accessSync, constants, existsSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join } from 'node:path'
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

export function diagnoseNodePtySpawnError(
  error: unknown,
  options: { platform?: NodeJS.Platform; arch?: string; packageRoot?: string } = {},
): Error {
  const err = error instanceof Error ? error : new Error(String(error))
  const platform = options.platform ?? process.platform
  if (platform !== 'darwin' || !/posix_spawnp failed/i.test(err.message)) {
    return err
  }
  let packageRoot = options.packageRoot
  if (!packageRoot) {
    try {
      const req = createRequire(import.meta.url)
      packageRoot = dirname(req.resolve('node-pty/package.json'))
    } catch {
      return err
    }
  }
  const arch = options.arch ?? process.arch
  const candidates = [
    join(packageRoot, 'build', 'Release', 'spawn-helper'),
    join(packageRoot, 'build', 'Debug', 'spawn-helper'),
    join(packageRoot, 'prebuilds', `${platform}-${arch}`, 'spawn-helper'),
  ]
  for (const helperPath of candidates) {
    if (!existsSync(helperPath)) continue
    try {
      accessSync(helperPath, constants.X_OK)
      return err
    } catch {
      return new Error(
        `posix_spawnp failed: ${helperPath} is not executable (run: chmod +x "${helperPath}")`,
        { cause: err },
      )
    }
  }
  return err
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
      let proc: ReturnType<NodePtyModule['spawn']>
      try {
        proc = mod.spawn(options.shell, options.args, {
          name: 'xterm-256color',
          cols: options.cols,
          rows: options.rows,
          cwd: options.cwd,
          env: options.env,
        })
      } catch (err) {
        throw diagnoseNodePtySpawnError(err)
      }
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
